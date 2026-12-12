import { describe, expect, test } from 'claude-code/testing'

import { base64Bytes, imageCells, pngSize } from './cells'

const pngHeader = (width: number, height: number): Uint8Array => {
  const bytes = new Uint8Array(24)
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
  bytes.set([0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52], 8)
  const view = new DataView(bytes.buffer)
  view.setUint32(16, width)
  view.setUint32(20, height)

  return bytes
}

describe('imageCells', () => {
  test('2倍密度の画素をCSSピクセルに直してマス数を切り上げる', async () => {
    expect(imageCells({ width: 400, height: 200 }, { width: 10, height: 20 }, 100)).toEqual({
      columns: 20,
      rows: 5,
    })
  })

  test('maxColumnsを超える幅は縦横比を保って縮める', async () => {
    expect(imageCells({ width: 4000, height: 1000 }, { width: 10, height: 20 }, 100)).toEqual({
      columns: 100,
      rows: 13,
    })
  })

  test('cellがなくても1以上255以下のマス数を返す', async () => {
    const cells = imageCells({ width: 2, height: 2 }, undefined, 100)
    expect(cells.columns).toBeGreaterThanOrEqual(1)
    expect(cells.rows).toBeGreaterThanOrEqual(1)

    const tall = imageCells({ width: 100, height: 100000 }, undefined, 100)
    expect(tall.rows).toBeLessThanOrEqual(255)
    expect(tall.columns).toBeGreaterThanOrEqual(1)
  })
})

describe('pngSize', () => {
  test('PNGの先頭24バイトのIHDRから幅と高さを読む', async () => {
    expect(pngSize(pngHeader(640, 480))).toEqual({ width: 640, height: 480 })
  })

  test('PNGでないバイト列にはundefinedを返す', async () => {
    expect(pngSize(new TextEncoder().encode('not a png, just some text'))).toBeUndefined()
    expect(pngSize(new Uint8Array(4))).toBeUndefined()
  })
})

describe('base64Bytes', () => {
  test('base64をバイト列に戻す', async () => {
    expect([...base64Bytes('iVBORw0KGgo=')]).toEqual([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    expect([...base64Bytes('YQ==')]).toEqual([0x61])
  })
})
