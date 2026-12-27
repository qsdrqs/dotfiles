// Usage: node extract-web-ui.mjs <opencode-release-binary> <output-dir>
//
// Release binaries embed the web UI in the format of packages/cli/src/app-archive.ts:
// a little-endian u32 index length, a JSON index of [offset, length] pairs, and the
// brotli-compressed assets.
import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import path from "node:path"
import { brotliDecompressSync } from "node:zlib"

const [binary, output] = process.argv.slice(2)
const data = readFileSync(binary)
const root = path.resolve(output)

function readArchive(start) {
  const body = start + 4 + data.readUInt32LE(start)
  if (body > data.length) return
  try {
    const index = JSON.parse(data.toString("utf8", start + 4, body))
    if (index["index.html"] && index["app_bg.wasm"]) return { index, body }
  } catch {
    // Other data in the binary can look like the start of an index.
  }
}

function findArchive() {
  // The first asset always starts at offset 0.
  const marker = '":[0,'
  for (let at = data.indexOf(marker); at !== -1; at = data.indexOf(marker, at + 1)) {
    const start = data.lastIndexOf('{"', at) - 4
    const archive = start >= 0 ? readArchive(start) : undefined
    if (archive) return archive
  }
  throw new Error(`No embedded web UI found in ${binary}`)
}

const { index, body } = findArchive()
for (const [name, [offset, length]] of Object.entries(index)) {
  const target = path.resolve(root, name)
  if (!target.startsWith(root + path.sep)) throw new Error(`Asset path escapes the output directory: ${name}`)
  mkdirSync(path.dirname(target), { recursive: true })
  writeFileSync(target, brotliDecompressSync(data.subarray(body + offset, body + offset + length)))
}
console.log(`Extracted ${Object.keys(index).length} web UI files`)
