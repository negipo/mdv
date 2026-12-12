export type Size = { width: number; height: number }

const PIXELS_PER_CSS_PIXEL = 2
const DEFAULT_CELL: Size = { width: 8, height: 16 }
const MAX_CELLS = 255
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
const IHDR = [0x49, 0x48, 0x44, 0x52]
const BASE64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

const clamp = (value: number, max: number): number => Math.min(Math.max(1, value), Math.max(1, max))

export const imageCells = (
  image: Size,
  cell: Size | undefined,
  maxColumns: number,
): { columns: number; rows: number } => {
  const { width, height } = cell ?? DEFAULT_CELL
  const columns = image.width / PIXELS_PER_CSS_PIXEL / width
  const rows = image.height / PIXELS_PER_CSS_PIXEL / height
  const scale = Math.min(1, maxColumns / columns, MAX_CELLS / rows)

  return {
    columns: clamp(Math.ceil(columns * scale), Math.min(maxColumns, MAX_CELLS)),
    rows: clamp(Math.ceil(rows * scale), MAX_CELLS),
  }
}

export const pngSize = (bytes: Uint8Array): Size | undefined => {
  if (bytes.length < 24) return undefined
  if (PNG_SIGNATURE.some((byte, i) => bytes[i] !== byte)) return undefined
  if (IHDR.some((byte, i) => bytes[12 + i] !== byte)) return undefined
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)

  return { width: view.getUint32(16), height: view.getUint32(20) }
}

export const base64Bytes = (text: string): Uint8Array => {
  const digits = text.replace(/=+$/, '')
  const bytes = new Uint8Array(Math.floor((digits.length * 3) / 4))
  let bits = 0
  let held = 0
  let at = 0
  for (const digit of digits) {
    held = ((held << 6) | BASE64.indexOf(digit)) & 0xffff
    bits += 6
    if (bits >= 8) {
      bits -= 8
      bytes[at++] = (held >> bits) & 0xff
    }
  }

  return bytes
}
