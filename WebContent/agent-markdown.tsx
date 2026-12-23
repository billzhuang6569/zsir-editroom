import MarkdownIt from "markdown-it"
import { createElement, memo, type ReactNode } from "react"

// The model can quote a document verbatim. Only formatting reaches React:
// no HTML, URLs, media, attributes or native actions from generated text.
const md = new MarkdownIt({ html:false, linkify:false, typographer:false })
md.core.ruler.before("inline", "isolated-closing-strong", state => {
  for (const token of state.tokens) {
    // A streamed reply may put the closing ** on its own line.
    if (token.type === "inline" && token.content.endsWith("\n**")) {
      token.content = token.content.replace(/(^|\n)(\*\*[^*\n]+?)\s*\n\*\*$/, "$1$2**")
    }
  }
})

type Token = ReturnType<typeof md.parse>[number]
const allowed = new Set("p strong em s blockquote ul ol li h1 h2 h3 h4 h5 h6 table thead tbody tr th td".split(" "))

function nodes(tokens:Token[]) {
  const root:ReactNode[] = []
  const stack = [root]
  tokens.forEach((token,key) => {
    if (token.hidden) return
    const {type, tag, content} = token
    const dest = stack[stack.length - 1]
    if (type === "inline") dest.push(<span key={key}>{nodes(token.children || [])}</span>)
    else if (type === "text" || type === "image") dest.push(content)
    else if (type === "softbreak" || type === "hardbreak") dest.push(<br key={key}/>)
    else if (type === "hr") dest.push(<hr key={key}/>)
    else if (type === "code_inline") dest.push(<code key={key}>{content}</code>)
    else if (type === "fence" || type === "code_block") dest.push(<pre key={key}><code>{content}</code></pre>)
    else if (allowed.has(tag)) {
      if (token.nesting === 1) stack.push([])
      if (token.nesting === -1 && stack.length > 1) {
        const children = stack.pop()!
        stack[stack.length-1].push(createElement(tag, {key}, children))
      }
    }
  })
  return root
}

export const AgentMarkdown = memo(function AgentMarkdown({ text }:{ text:string }) {
  try {
    return <div className="markdown">{nodes(md.parse(text, {}))}</div>
  } catch {
    return <span>{text}</span>
  }
})
