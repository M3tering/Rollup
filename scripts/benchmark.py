"""Run with python3 scripts/benchmark.py after forge build. Uses a disposable Anvil."""
import atexit, json, os, socket, subprocess, time, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
with socket.socket() as listener:
 listener.bind(("127.0.0.1", 0))
 port = listener.getsockname()[1]
URL = f'http://127.0.0.1:{port}'
node = subprocess.Popen(['anvil', '--host', '127.0.0.1', '--port', str(port), '--hardfork', 'osaka', '--silent'])
@atexit.register
def stop():
 node.terminate()
 node.wait(timeout=10)
for _ in range(100):
 if node.poll() is not None: raise RuntimeError("Anvil exited")
 try:
  with socket.create_connection(('127.0.0.1',port), timeout=0.1): break
 except OSError: time.sleep(0.05)
else: raise RuntimeError("Anvil startup timeout")

def rpc(method,params):
 data=json.dumps({'jsonrpc':'2.0','id':1,'method':method,'params':params}).encode()
 response=json.load(urllib.request.urlopen(urllib.request.Request(URL,data,{'Content-Type':'application/json'})))
 if 'error' in response: raise RuntimeError(response['error'])
 return response['result']
def batch(items):
 result=[]
 for start in range(0,len(items),256):
  entries=[{'jsonrpc':'2.0','id':i,'method':m,'params':p} for i,(m,p) in enumerate(items[start:start+256])]
  data=json.dumps(entries).encode()
  responses=json.load(urllib.request.urlopen(urllib.request.Request(URL,data,{'Content-Type':'application/json'})))
  for item in sorted(responses,key=lambda x:x['id']):
   if 'error' in item: raise RuntimeError(item['error'])
   result.append(item['result'])
 return result
word=lambda n:n.to_bytes(32,'big')
hx=lambda b:'0x'+b.hex()
def hashbytes(b):return bytes.fromhex(rpc('web3_sha3',[hx(b)])[2:])
target='0x0000000000000000000000000000000000003333'
verifier='0x397A5f7f3dBd538f23DE225B51f532c34448dA9B'
rpc('anvil_setCode',[target,json.loads((ROOT/'out/Rollup.sol/Rollup.json').read_text())['deployedBytecode']['object']])
rpc('anvil_setCode',[verifier,json.loads((ROOT/'out/Rollup.t.sol/TestVerifier.json').read_text())['deployedBytecode']['object']])
account=rpc('eth_accounts',[])[0]
chain=int(rpc('eth_chainId',[]),16)
base=int.from_bytes(hashbytes(word(0)),'big')
ceiling=1600
slots=batch([('web3_sha3',[hx(word(m)+word(1))]) for m in range(ceiling*4)])
batch([('anvil_setStorageAt',[target,slot,hx(word(7))]) for slot in slots])
selector=hashbytes(b'commitState(bytes,bytes)')[:4]
keys_hash=hashbytes(word(7)*4)
worst = os.environ.get("WORST_WORD") == "1"
# For all-nonzero claim bytes, preserve three higher accounts on reused slots.
account_mwh = (1<<64)-2 if worst else 10_001_000_000
new = sum(account_mwh<<(64*i) for i in range(4))
old = sum(((account_mwh+1 if i else account_mwh-1) if worst else 10_000_000_000)<<(64*i) for i in range(4))
def calldata(count):
 payload=b''.join(i.to_bytes(4,'big')+word(new) for i in range(count))
 transcript=word(chain)+bytes.fromhex(target[2:])+b''.join(i.to_bytes(4,'big')+word(new)+keys_hash for i in range(count))
 proof=hashbytes(transcript)
 padded=payload+b'\0'*((-len(payload))%32)
 return hx(selector+word(64)+word(96+len(padded))+word(len(payload))+padded+word(len(proof))+proof)
def call(count):
 return {'from':account,'to':target,'data':calldata(count),'gas':hex(16_777_216)}
results={'environment':'Anvil 1.8.1 Osaka, 16,777,216 transaction cap, mock verifier and 32-byte mock proof','all_nonzero_claim_bytes':worst,'measurements':[]}
for fresh in [False,True]:
 batch([('anvil_setStorageAt',[target,hx(word(base+i)),hx(word(0 if fresh else old))]) for i in range(ceiling)])
 rpc('anvil_setStorageAt',[target,hx(word(0)),hx(word(0 if fresh else ceiling))])
 low,high=0,ceiling
 while low<high:
  middle=(low+high+1)//2
  try: rpc('eth_call',[call(middle),'latest']);fits=True
  except RuntimeError as error:
   if 'out of gas' not in str(error).lower() and 'outofgas' not in str(error).lower() and 'oog' not in str(error).lower(): raise
   fits=False
  if fits:low=middle
  else:high=middle-1
 # eth_call does not change state; receipt measurement is isolated by snapshot/revert.
 row={'fresh':fresh,'maximum_words_mock_only':low,'samples':[]}
 for count in sorted(set([128,322 if fresh else 647,512,low,low+1])):
  snapshot=rpc('evm_snapshot',[])
  request=call(count)
  try:
   tx=rpc('eth_sendTransaction',[request])
   for attempt in range(100):
    receipt=rpc('eth_getTransactionReceipt',[tx])
    if receipt is not None: break
    time.sleep(0.05)
   if receipt is None: raise RuntimeError('local receipt timeout')
   row['samples'].append({'words':count,'gas_used':int(receipt['gasUsed'],16),'success':int(receipt['status'],16)==1})
  finally:rpc('evm_revert',[snapshot])
 assert 0 < low < ceiling
 assert all(sample['success'] == (sample['words'] <= low) for sample in row['samples'])
 print(json.dumps(row),flush=True)
 results['measurements'].append(row)
(ROOT/'benchmarks'/('transaction-gas-worst.json' if worst else 'transaction-gas.json')).write_text(json.dumps(results,indent=2)+'\n')
