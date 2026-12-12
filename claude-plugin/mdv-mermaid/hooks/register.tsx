import type { EngineInterface, Register } from 'claude-code'

import type { MdvMermaidRender } from '../types'
import { base64Bytes, imageCells, pngSize } from './cells'

const renders = { plugin: 'mdv-mermaid', key: 'renders' } as const

const MDV_PATHS = ['/opt/homebrew/bin/mdv', '/usr/local/bin/mdv']
const RENDER_TIMEOUT_MS = 20000
const PNG_HEADER_BASE64_LENGTH = 32

const sha256 = async (text: string): Promise<string> => {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))

  return [...new Uint8Array(digest)].map(byte => byte.toString(16).padStart(2, '0')).join('')
}

const messageOf = (error: unknown): string =>
  (error instanceof Error ? error.message : String(error)).split('\n')[0] ?? ''

const reasonOf = (stderr: string, exitCode: number): string => {
  const line = stderr
    .split('\n')
    .map(text => text.trim())
    .find(text => text !== '')

  return line === undefined ? `mdv exited with code ${exitCode}` : line.replace(/^mdv: /, '')
}

const isFile = ($: EngineInterface, path: string): Promise<boolean> =>
  $.fs.stat(path).then(
    stat => stat.kind === 'file',
    () => false,
  )

const cacheDir = async ($: EngineInterface): Promise<string | undefined> => {
  const home = await $.env.get('HOME')

  return home === undefined || home === '' ? undefined : `${home}/Library/Caches/mdv/mermaid`
}

const findMdv = async ($: EngineInterface): Promise<string | undefined> => {
  const fromEnv = await $.env.get('MDV_BIN')
  for (const path of [fromEnv, ...MDV_PATHS]) {
    if (path !== undefined && path !== '' && (await isFile($, path))) return path
  }

  return undefined
}

const readPng = async ($: EngineInterface, path: string) => {
  const { base64 } = await $.fs.read(path, { as: 'bytes' })
  const size = pngSize(base64Bytes(base64.slice(0, PNG_HEADER_BASE64_LENGTH)))
  if (size === undefined) throw new Error(`not a PNG: ${path}`)

  return { base64, ...size }
}

const render = async ($: EngineInterface, source: string, id: string): Promise<MdvMermaidRender> => {
  const dir = await cacheDir($)
  if (dir === undefined) return { status: 'failed', reason: 'HOME is not set' }
  const mdv = await findMdv($)
  if (mdv === undefined) return { status: 'failed', reason: 'mdv command not found' }

  const path = `${dir}/${id}.png`
  await $.process.run(['/bin/mkdir', '-p', dir])
  const { exitCode, stderr } = await $.process.run([mdv, '--render-mermaid', '-o', path], {
    stdin: source,
    timeoutMs: RENDER_TIMEOUT_MS,
  })
  if (exitCode !== 0) return { status: 'failed', reason: reasonOf(stderr, exitCode) }
  const { width, height } = await readPng($, path)

  return { status: 'done', path, width, height }
}

const renderInBackground = async ($: EngineInterface, source: string, id: string): Promise<void> => {
  const ref = { ...renders, id }
  const claim = await $.state.set(ref, { status: 'rendering' }, { ifVersion: 0 })
  if (!claim.isSet) return
  const result = await render($, source, id).catch(
    (error): MdvMermaidRender => ({ status: 'failed', reason: messageOf(error) }),
  )
  await $.state.set(ref, result)
}

export const register: Register = on => {
  on('ui.render', { component: 'CodeBlock', props: { language: 'mermaid' } }, async ($, e, next) => {
    if (!e.props.isClosed) return next(e)

    const { Box, Text, Image } = $.ui.resolve(e)
    const source = e.props.source
    const withReason = async (reason: string) => (
      <Box flexDirection="column">
        {await next(e)}
        <Text dimColor>{`mermaid: ${reason}`}</Text>
      </Box>
    )

    try {
      const id = await sha256(source)
      const { value } = await $.state.get({ ...renders, id })
      const dir = await cacheDir($)
      const cached = dir === undefined ? undefined : `${dir}/${id}.png`
      const isCached =
        (value === undefined || value.status === 'failed') && cached !== undefined && (await isFile($, cached))
      if (value?.status === 'failed' && !isCached) return withReason(value.reason)

      const path = value?.status === 'done' ? value.path : isCached ? cached : undefined
      if (path === undefined) {
        if (value === undefined) {
          $.clock.after(0, () => {
            void renderInBackground($, source, id).catch(() => undefined)
          })
        }

        return <Text dimColor>Rendering mermaid…</Text>
      }

      const png = await readPng($, path)
      const { value: cell } = await $.state.get({ plugin: 'engine', key: 'cellPixels' })
      const { columns, rows } = imageCells(png, cell, (e.viewport?.columns ?? 100) - 4)

      return <Image source={{ png: png.base64 }} columns={columns} rows={rows} alt={source} />
    } catch (error) {
      return withReason(messageOf(error))
    }
  })
}
