import { describe, expect, mock, test } from 'claude-code/testing'
import type { On, ProcessRunResult } from 'claude-code'

const SOURCE = 'graph TD\n  A --> B\n'
const HOME = '/Users/tester'
const MDV = '/opt/homebrew/bin/mdv'
const PNG_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAMgAAABkCAIAAABM5OhcAAAAxklEQVR42u3SMQ0AAAzDsPIn3aKYtMOGECWFA5EAY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWGAsjIWxwFgYC2OBsTAWxgJjYSyMBcbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWBgLjIWxMBYYC2NhLDAWxsJYYCx+GyYcg0iDFNMFAAAAAElFTkSuQmCC'

const codeBlock = (isClosed: boolean) =>
  ({
    plugin: 'mdv-mermaid',
    surface: 'terminal',
    component: 'CodeBlock',
    requestId: 'block-1',
    props: { language: 'mermaid', source: isClosed ? SOURCE : '', isClosed },
    viewport: { columns: 104, rows: 40 },
  }) as const

type Run = { argv: readonly string[]; stdin: string | undefined; finish: (result: ProcessRunResult) => void }

const ran = (exitCode: number, stderr = ''): ProcessRunResult => ({
  exitCode,
  stdout: '',
  stderr,
  isStdoutTruncated: false,
  isStderrTruncated: false,
})

const world = (on: On, options: { files?: string[]; env?: Record<string, string> } = {}) => {
  const files = new Set(options.files ?? [MDV])
  const runs: Run[] = []
  const argvs: (readonly string[])[] = []

  mock.env(on, { HOME, ...options.env })
  on('fs.stat', (_, e) =>
    files.has(e.path)
      ? { value: { kind: 'file', size: 1, mtimeMs: 0, isLink: false, version: 1 } }
      : { deny: `stat ${e.path} failed: ENOENT` },
  )
  on('fs.read', (_, e) => (files.has(e.path) ? { value: { base64: PNG_BASE64 } } : { deny: 'ENOENT' }))
  on('process.run', async (_, e) => {
    argvs.push(e.argv)
    if (e.argv[0] === '/bin/mkdir') return { value: ran(0) }

    return new Promise<{ value: ProcessRunResult }>(resolve => {
      runs.push({
        argv: e.argv,
        stdin: e.init?.stdin,
        finish: result => {
          const out = e.argv[e.argv.indexOf('-o') + 1]
          if (result.exitCode === 0 && out !== undefined) files.add(out)
          resolve({ value: result })
        },
      })
    })
  })

  return { runs, argvs, files }
}

describe('mdv-mermaid', () => {
  test('開いたブロックは元の文字のまま流す', async ($, on) => {
    const { runs } = world(on)
    on('ui.render', ($, e) => {
      const { Text } = $.ui.resolve(e)

      return <Text>engine block</Text>
    })

    const ui = await $.ui.mount(codeBlock(false))

    expect((await ui.find({ type: 'Text', text: /engine block/ }))?.text).toBe('engine block')
    expect(runs).toHaveLength(0)
    await ui.unmount()
  })

  test('閉じたブロックはmdvを1回だけ呼び、描けたらImageに替わり、2回目は呼ばない', async ($, on) => {
    const clock = mock.clock(on)
    const { runs, argvs } = world(on)

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect(runs).toHaveLength(1)
    expect(argvs[0]).toEqual(['/bin/mkdir', '-p', `${HOME}/Library/Caches/mdv/mermaid`])
    expect(runs[0]?.argv).toEqual([MDV, '--render-mermaid', '-o', expect.stringMatching(/^\/Users\/tester\/Library\/Caches\/mdv\/mermaid\/[0-9a-f]{64}\.png$/)])
    expect(runs[0]?.stdin).toBe(SOURCE)
    expect((await ui.find({ type: 'Text', text: /Rendering mermaid…/ }))?.text).toBe('Rendering mermaid…')

    runs[0]?.finish(ran(0))
    await clock.settle()

    const image = await ui.find({ type: 'Image' })
    expect(image?.props.alt).toBe(SOURCE)
    expect(image?.props.source).toEqual({ png: PNG_BASE64 })
    expect(image?.props.columns).toBe(13)
    expect(image?.props.rows).toBe(4)
    await ui.unmount()

    const again = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect((await again.find({ type: 'Image' }))?.props.alt).toBe(SOURCE)
    expect(runs).toHaveLength(1)
    await again.unmount()
  })

  test('保存済みのPNGがあればmdvを呼ばずに描く', async ($, on) => {
    const clock = mock.clock(on)
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(SOURCE))
    const id = [...new Uint8Array(digest)].map(byte => byte.toString(16).padStart(2, '0')).join('')
    const { runs } = world(on, { files: [MDV, `${HOME}/Library/Caches/mdv/mermaid/${id}.png`] })

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect((await ui.find({ type: 'Image' }))?.props.alt).toBe(SOURCE)
    expect(runs).toHaveLength(0)
    await ui.unmount()
  })

  test('mdvが失敗したら元の文字の下に理由を1行出す', async ($, on) => {
    const clock = mock.clock(on)
    const { runs } = world(on)
    on('ui.render', ($, e) => {
      const { Text } = $.ui.resolve(e)

      return <Text>engine block</Text>
    })

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()
    runs[0]?.finish(ran(1, 'mdv: Parse error\n'))
    await clock.settle()

    expect(await ui.find({ type: 'Text', text: /engine block/ })).toBeDefined()
    expect((await ui.find({ type: 'Text', text: /^mermaid:/ }))?.text).toBe('mermaid: Parse error')
    await ui.unmount()
  })

  test('mdvが失敗したあとにアプリが同じPNGを書いていれば、理由ではなく画像を描く', async ($, on) => {
    const clock = mock.clock(on)
    const { runs, files } = world(on)
    on('ui.render', ($, e) => {
      const { Text } = $.ui.resolve(e)

      return <Text>engine block</Text>
    })

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()
    runs[0]?.finish(ran(1, 'mdv: timed out waiting for mdv\n'))
    await clock.settle()
    expect((await ui.find({ type: 'Text', text: /^mermaid:/ }))?.text).toBe('mermaid: timed out waiting for mdv')
    await ui.unmount()

    const out = runs[0]?.argv[runs[0].argv.indexOf('-o') + 1]
    expect(out).toBeDefined()
    if (out !== undefined) files.add(out)

    const again = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect((await again.find({ type: 'Image' }))?.props.alt).toBe(SOURCE)
    expect(await again.find({ type: 'Text', text: /^mermaid:/ })).toBeUndefined()
    expect(runs).toHaveLength(1)
    await again.unmount()
  })

  test('mdvが見つからなければ元の文字の下にその旨を出す', async ($, on) => {
    const clock = mock.clock(on)
    const { runs } = world(on, { files: [] })
    on('ui.render', ($, e) => {
      const { Text } = $.ui.resolve(e)

      return <Text>engine block</Text>
    })

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect(runs).toHaveLength(0)
    expect(await ui.find({ type: 'Text', text: /engine block/ })).toBeDefined()
    expect((await ui.find({ type: 'Text', text: /^mermaid:/ }))?.text).toBe('mermaid: mdv command not found')
    await ui.unmount()
  })

  test('MDV_BINがあればそれを使う', async ($, on) => {
    const clock = mock.clock(on)
    const { runs } = world(on, { files: ['/custom/mdv', MDV], env: { MDV_BIN: '/custom/mdv' } })

    const ui = await $.ui.mount(codeBlock(true))
    await clock.settle()

    expect(runs[0]?.argv[0]).toBe('/custom/mdv')
    await ui.unmount()
  })
})
