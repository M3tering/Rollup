// Cross-repository check on a private Anvil. Requires a sibling Prover checkout.
const { spawn, execFile } = require('node:child_process')
const execute = require('node:util').promisify(execFile)
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { setTimeout: delay } = require('node:timers/promises')
const { keccak256, toBeHex, concat, Interface } = require('ethers')
const artifact = require('../out/Rollup.sol/Rollup.json')
const verifierArtifact = require('../out/Rollup.t.sol/TestVerifier.json')
const rollup = '0x' + '33'.repeat(20)
const verifier = '0x397A5f7f3dBd538f23DE225B51f532c34448dA9B'
const abi = new Interface(artifact.abi)
const word = x => toBeHex(x,32)
const prover = path.resolve(__dirname, '../../Prover')
const host = process.env.PROVER_BINARY || path.join(prover, 'target/debug/m3tering-prover')
const out = fs.mkdtempSync(path.join(os.tmpdir(), 'rollup-check-'))
const anvil = spawn('anvil', ['--host','127.0.0.1','--port','0','--chain-id','11155111',
  '--gas-limit','200000000','--hardfork','osaka'], {stdio:['ignore','pipe','inherit']})
let url
async function rpc(method,...params) {
  if (anvil.exitCode !== null) throw Error('Anvil stopped')
  const response = await fetch(url,{method:'POST',headers:{'content-type':'application/json'},
    body:JSON.stringify({id:1,jsonrpc:'2.0',method,params}), signal:AbortSignal.timeout(10000)})
  const {result,error} = await response.json()
  if (error) throw Error(method+' '+error.message)
  return result
}
async function run() {
  let startup = ''
  anvil.stdout.on('data', chunk => {
    if (url) return
    startup += chunk
    const address = startup.match(/Listening on (127\.0\.0\.1:\d+)\s/)
    if (address) { url = 'http://' + address[1]; startup = '' }
  })
  for (let i=0;i<100 && !url;i++) await delay(100)
  if (!url) throw Error('Local Anvil did not start')
  const [from] = await rpc('eth_accounts')
  // Default covers two proof requests. Capacity mode covers 75.
  const capacity = process.argv.includes('--capacity')
  const count = capacity ? 1200 : 17
  const fixture = await execute(process.execPath,[path.join(prover,'ops/account-fixture.cjs'),count,4],
    {maxBuffer: 4 * 1024 * 1024})
  const samples = JSON.parse(fixture.stdout)
  await rpc('anvil_setCode',rollup,artifact.deployedBytecode.object)
  await rpc('anvil_setCode',verifier,verifierArtifact.deployedBytecode.object)
  if (capacity) {
    // Pre-seed existing words. This tests the split-budget planner and storage
    // results on Osaka. Only the Sepolia benchmark measures repriced gas.
    await rpc('anvil_setStorageAt',rollup,word(0),word(count))
    const base = BigInt(keccak256(word(0)))
    for (let slot = 0; slot < count; slot++)
      await rpc('anvil_setStorageAt',rollup,word(base+BigInt(slot)),word(1))
  }
  for (const id of Object.keys(samples.actions)) {
    const key = samples.keys[Math.floor(id/4)][id%4]
    await rpc('anvil_setStorageAt',rollup,keccak256(concat([word(id),word(1)])),key)
  }
  await rpc('anvil_mine','0x60')
  const file = path.join(out,'actions.json')
  fs.writeFileSync(file,JSON.stringify(samples.actions))
  const env = {RPC_URL:url,ACTIONS_FILE:file,OUTPUT_DIR:out,ROLLUP_ADDRESS:rollup,CHAIN_ID:'11155111',GAS_SCHEDULE:capacity?'glamsterdam-model':'current'}
  // Keep the event loop draining Anvil logs during the planner's RPC calls.
  const plan = await execute(host,['plan'],{env,timeout:capacity?600000:90000})
  process.stdout.write(plan.stdout)
  const {public_values,payload} = require(path.join(out,'transition.json'))
  const input = require(path.join(out,'input.json'))
  const data = abi.encodeFunctionData('commitState',[input.anchor.number,Buffer.from(payload),public_values])
  const tx = await rpc('eth_sendTransaction',{from,to:rollup,data,gas:'0xf00000'})
  let receipt
  for (let i=0;i<60 && !receipt;i++) {
    await delay(150)
    receipt = await rpc('eth_getTransactionReceipt',tx)
  }
  if (receipt?.status !== '0x1') throw Error('Local commit failed')
  const updates = Buffer.from(abi.parseLog(receipt.logs[0]).args[0].slice(2),'hex')
  if (updates.length !== 36*count) throw Error('Wrong event length')
  for (let slot=0;slot<count;slot++) {
    const data = abi.encodeFunctionData('words',[slot])
    const w = BigInt(await rpc('eth_call',{to:rollup,data},'latest'))
    if (updates.readUInt32BE(36*slot) !== slot ||
        w !== BigInt('0x'+updates.subarray(36*slot+4,36*slot+36).toString('hex'))) throw Error('Event mismatch')
    for (let lane=0;lane<4;lane++) {
      const expected = BigInt('0x'+samples.actions[slot*4+lane][0].message)/256n
      if (BigInt.asUintN(56,w>>BigInt(56*lane)) !== expected) throw Error('Account mismatch')
      if (slot === 0 || slot === count-1) {
        const getter = abi.encodeFunctionData('account',[slot*4+lane])
        const settled = BigInt(await rpc('eth_call',{to:rollup,data:getter},'latest'))
        if (settled !== expected*256n) throw Error('Getter must return settled mWh')
      }
    }
  }
  console.log(`Verified ${count*4} accounts, ${count} words and the merged event on Anvil`)
}
run().catch(error=>{console.error(error.message);process.exitCode=1}).finally(()=>{
  anvil.kill()
  fs.rmSync(out,{recursive:true,force:true})
})
