// Run after forge build with ethers v6 installed, RPC_URL pointing to Sepolia.
// Read-only state overrides. Replace the verifier with a public-digest assertion.
const {keccak256,toBeHex,Interface,toQuantity,concat,AbiCoder}=require('ethers')
const word=x=>toBeHex(x,32)
const code=process.env.RUNTIME || require('../out/Rollup.sol/Rollup.json').deployedBytecode.object
const target='0x0000000000000000000000000000000000003333', verifier='0x397A5f7f3dBd538f23DE225B51f532c34448dA9B'
const iface=new Interface(['function commitState(uint64 anchor,bytes updates,bytes proof)'])
const base=BigInt(keccak256(word(0)))
const check=hash=>'0x6084357f'+hash.slice(2)+'14602b575f5ffd5b00'
async function rpc(method,params) {
  const response=await fetch(process.env.RPC_URL,{method:'POST',headers:{'content-type':'application/json'},
    body:JSON.stringify({id:1,jsonrpc:'2.0',method,params}),signal:AbortSignal.timeout(30000)})
  if(!response.ok)throw Error('http '+response.status)
  const {result,error}=await response.json()
  if(error)throw Error(error.message.slice(0,125))
  return result
}
async function test(head,n,scenario='overlap',method='simulate',reserve=false){
  const anchor=Number(head.number)-1
  const pack=a=>[...a].reverse().map(x=>toBeHex(x,7).slice(2)).join('')
  const hi=2n**54n-1n // all seven bytes nonzero and reachable from a uint64 mWh reading
  const fresh=scenario.startsWith('fresh')
  const state={[word(0)]:word(fresh?0:n),[word(2)]:word(1)}
  let payload='0x', expected='0x'
  for(let i=0;i<n;i++){
    const slot=toBeHex(i,4).slice(2)
    const prev=fresh?[0n,0n,0n,0n]:scenario==='overlap'?[hi-2n,hi,hi,hi]:[1n,2n,3n,4n]
    const claims=Array(4).fill(hi-1n)
    if(scenario.endsWith('sparse'))claims.fill(0n,1)
    const cp=fresh?0:scenario==='mixed'&&i%2?anchor+1:anchor-1
    const meta=toBeHex(cp,4).slice(2)
    if(!fresh)state[word(base+BigInt(i))]='0x'+meta+pack(prev)
    payload+=slot+pack(claims)
    expected+=slot+meta+pack(prev.map((x,j)=>cp<=anchor&&claims[j]>x?claims[j]:x))
  }
  const hash=keccak256(concat([word(11155111),target,head.parentHash,payload]))
  const data=iface.encodeFunctionData('commitState',[anchor,payload,'0x'+'ff'.repeat(356)])
  // Same read-only 10,000-iteration verifier allowance as the Prover's gas admission.
  const verifierCode=reserve?'0x6127105b60019003806003575000':check(hash)
  const stateOverrides={[target]:{code,stateDiff:state},[verifier]:{code:verifierCode}}
  const tx={to:target,gas:toQuantity(reserve?170000000:fresh?128000000:16777216),data}
  if(method==='estimate')return Number(await rpc('eth_estimateGas',[tx,head.number,stateOverrides]))
  const [block]=await rpc('eth_simulateV1',[{blockStateCalls:[{stateOverrides,calls:[tx]}],validation:false},head.number])
  const [out]=block.calls
  if(out.status!=='0x1'||out.logs[0]?.data!==AbiCoder.defaultAbiCoder().encode(['bytes'],[expected]))
    throw Error(out.error?.message||'unexpected event')
  return Number(out.gasUsed)
}
;(async()=>{
  if(Number(await rpc('eth_chainId',[]))!==11155111)throw Error('Sepolia required')
  const head=await rpc('eth_getBlockByNumber',[process.env.BLOCK||'finalized',false])
  console.log(JSON.stringify({block:Number(head.number),gasLimit:Number(head.gasLimit)}))
  const cases=JSON.parse(process.argv[2]||'[[4,"mixed"],[891,"dense"],[891],[100,"fresh"],[200,"fresh"],[355,"fresh","estimate"],[1116],[1118,"dense"],[1226],[1228,"dense"]]')
  for(const args of cases){
    try{console.log(JSON.stringify({args,gas:await test(head,...args)}))}
    catch(e){console.error(JSON.stringify({args,error:e.message}));process.exitCode=1}
  }
})()
