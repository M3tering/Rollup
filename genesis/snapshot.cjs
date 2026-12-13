// Build the private trie witness and public constructor state from an Ethereum RPC.
// Candidate meter IDs come from an indexer. A missing occupied slot fails the guest's root check.
const fs = require('node:fs/promises')
const path = require('node:path')
const { AbiCoder, JsonRpcProvider, ZeroHash, concat, encodeRlp, getAddress, getBytes,
  keccak256, toBeHex, toQuantity } = require('ethers')

const word = n => toBeHex(n, 32)
const scalar = n => BigInt(n) === 0n ? '0x' : toBeHex(BigInt(n))
const base = BigInt(keccak256(ZeroHash))
const mappingSlot = (key, slot) => keccak256(concat([word(key), word(slot)]))

function headerRlp(b) {
  const fields = [b.parentHash, b.sha3Uncles, b.miner, b.stateRoot, b.transactionsRoot,
    b.receiptsRoot, b.logsBloom, scalar(b.difficulty), scalar(b.number), scalar(b.gasLimit),
    scalar(b.gasUsed), scalar(b.timestamp), b.extraData, b.mixHash, b.nonce]
  for (const [name, integer] of [['baseFeePerGas', true], ['withdrawalsRoot'], ['blobGasUsed', true],
    ['excessBlobGas', true], ['parentBeaconBlockRoot'], ['requestsHash'], ['blockAccessListHash'], ['slotNumber', true]]) {
    if (b[name] != null) fields.push(integer ? scalar(b[name]) : b[name])
  }
  const header = encodeRlp(fields)
  if (keccak256(header) !== b.hash) throw Error('Unsupported or inconsistent block header')
  return header
}

async function main() {
  const [addr, block, idsPath, output] = process.argv.slice(2)
  if (!process.env.RPC_URL || !output) throw Error('Usage: RPC_URL=... node snapshot.cjs PARENT BLOCK_NUMBER IDS.json OUTPUT_DIR')
  const parent = getAddress(addr)
  const ids = JSON.parse(await fs.readFile(idsPath, 'utf8'))
  if (!Array.isArray(ids) || !ids.every(id => Number.isSafeInteger(id) && id >= 0 && id < 2 ** 34)) throw Error('Invalid meter IDs')
  const rpc = new JsonRpcProvider(process.env.RPC_URL)
  try {
    const requested = ['latest', 'finalized'].includes(block) ? block : toQuantity(BigInt(block))
    const b = await rpc.send('eth_getBlockByNumber', [requested, false])
    const tag = b.number
    const account = await rpc.send('eth_getProof', [parent, [], tag])
    const header = headerRlp(b)
    const storage = new Map()
    async function readSlots(keys) {
      const unique = [...new Set(keys)]
      for (let i = 0; i < unique.length; i += 16) {
        await Promise.all(unique.slice(i, i + 16).map(async key => {
          storage.set(key, BigInt(await rpc.send('eth_getStorageAt', [parent, key, tag])))
        }))
      }
    }
    const keySlots = ids.map(id => mappingSlot(id, 1))
    const indices = [...new Set(ids.map(id => Math.floor(id / 4)))].sort((a, b) => a - b)
    await readSlots([ZeroHash, word(2), ...indices.map(i => word(base + BigInt(i))), ...keySlots])
    await readSlots(keySlots.map(key => storage.get(key)).filter(key => key !== 0n).map(key => mappingSlot(key, 3)))
    const length = storage.get(ZeroHash)
    if (length > 2n ** 32n) throw Error('Unsupported parent words layout')
    const records = concat(indices.filter(i => BigInt(i) < length && storage.get(word(base + BigInt(i))) !== 0n)
      .map(i => concat([toBeHex(i, 4), word(storage.get(word(base + BigInt(i))))])))
    const slots = [...storage].filter(([, value]) => value !== 0n)
      .sort(([a], [b]) => a < b ? -1 : 1).map(([key, value]) => [key, scalar(value)])
    const witness = encodeRlp([header, parent, [scalar(account.nonce), scalar(account.balance),
      account.storageHash, account.codeHash], account.accountProof, slots])
    const publicValues = AbiCoder.defaultAbiCoder().encode(['address','bytes32','uint256','bytes32'],
      [parent, b.hash, length, keccak256(records)])
    await fs.mkdir(output, {recursive: true})
    await fs.writeFile(path.join(output, 'witness.rlp'), getBytes(witness))
    await fs.writeFile(path.join(output, 'snapshot.json'), JSON.stringify({
      parent, blockNumber: Number(BigInt(b.number)), blockHash: b.hash, length: Number(length), records, publicValues
    }, null, 2) + '\n')
  } finally { rpc.destroy() }
}
main().catch(error => { console.error(error.error?.message || error.shortMessage || error.message); process.exitCode = 1 })
