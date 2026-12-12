export type MdvMermaidRender =
  | { status: 'rendering' }
  | { status: 'done'; path: string; width: number; height: number }
  | { status: 'failed'; reason: string }

declare module 'claude-code' {
  interface PluginState {
    'mdv-mermaid': { renders: StateFamily<MdvMermaidRender> }
  }
}
