// Isolate the marginal verification cost with a historical, valid Groth16 proof.
// This is a read-only replay on Sepolia. It does not prove a new batch.
const { Interface } = require('ethers')
const height = '0xbd907a'
const txHash = '0xbee788bf3711adb7184eeb06b8b304841d907bf1ecf434ae6644c544cff555ce'
const digest = '0x41eb0d2a9c4d3e010304cc79f0e18ac74a16fff0ab5b04112aad2b8178b67b4a'
const gateway = '0x397A5f7f3dBd538f23DE225B51f532c34448dA9B'
const relay = '0x' + '56'.repeat(20)
async function rpc(method, params) {
  const response = await fetch(process.env.RPC_URL, {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({id: 1, jsonrpc: '2.0', method, params}), signal: AbortSignal.timeout(30000)
  })
  if (!response.ok) throw Error('HTTP ' + response.status)
  const {result, error} = await response.json()
  if (error) throw Error(error.message.slice(0, 100))
  return result
}
async function measure(data, overrides) {
  // Copy calldata, record GAS, STATICCALL the gateway and return the gas difference
  // plus the success bit. Measuring inside the EVM avoids the transaction data floor.
  const code = '0x365f6020375a5f525f5f36602073' + gateway.slice(2) + '5afa6020525a5f51035f5260405ff3'
  const stateOverrides = {...overrides, [relay]: {code}}
  const calls = [{to: relay, gas: '0x1e8480', data}]
  const [block] = await rpc('eth_simulateV1', [{blockStateCalls:[{stateOverrides, calls}], validation:false}, height])
  const [call] = block.calls
  if (call.status !== '0x1' || call.returnData.length !== 130 || BigInt('0x'+call.returnData.slice(66)) !== 1n)
    throw Error('Verification failed')
  return Number(call.returnData.slice(0,66))
}
async function run() {
  if (Number(await rpc('eth_chainId', [])) !== 11155111) throw Error('Sepolia required')
  const tx = await rpc('eth_getTransactionByHash', [txHash])
  const abi = new Interface(['function commitState(bytes updates,bytes proof)',
    'function SP1_PROGRAM_VKEY() view returns (bytes32)', 'function verifyProof(bytes32,bytes,bytes) view'])
  const key = await rpc('eth_call', [{to:tx.to,data:abi.encodeFunctionData('SP1_PROGRAM_VKEY')}, tx.blockNumber])
  const proof = abi.decodeFunctionData('commitState',tx.input)[1]
  if (proof.slice(0,10) !== '0x4388a21c' || proof.length !== 714) throw Error('Unexpected proof format')
  const data = abi.encodeFunctionData('verifyProof',[key,digest,proof])
  const real = await measure(data, {})
  const mock = await measure(data, {[gateway]: {code: '0x6084357f'+digest.slice(2)+'14602b575f5ffd5b00'}})
  console.log(JSON.stringify({block:Number(height), txHash, real, mock, marginal:real-mock}))
}
run().catch(error=>{console.error(error.message);process.exitCode=1})
