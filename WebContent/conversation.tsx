import { createRoot } from "react-dom/client"
import { Message, MessageContent } from "./ai-message"
import { useLayoutEffect } from "react"
import { ThinkingLoader } from "./thinking-loader-clean"
import { AgentMarkdown } from "./agent-markdown"

// A local read-only surface. Only message identity and layout metrics go back to AppKit.
// Text (including a quote containing markup) is always rendered as a text node.
type ThreadMessage = { id: string, request: string, reply: string, timecode?: string,
  parts?: { text?: string, slot?: string }[] }
type State = {
  messages: ThreadMessage[], step: string, colors: Record<string,string>, reduce: boolean, language:string
  deliveries?:Record<string,number>
  layoutID?:string
}

const dialog = document.getElementById("dialog")!
const root = createRoot(dialog)
function measure() {
  const latest = dialog.querySelector("article:last-child") as HTMLElement | null
  const slots = Array.from(dialog.querySelectorAll<HTMLElement>(".delivery"))
  window.webkit.messageHandlers.threadHeight.postMessage({
    height: Math.ceil(dialog.getBoundingClientRect().height),
    top: latest?.offsetTop ?? 0,
    layoutID: latest?.dataset.layout,
    slots: Object.fromEntries(slots.map(slot=>[slot.dataset.owner,slot.offsetTop])),
    message: latest?.dataset.id ?? ""
  })
}

function Thread({ messages, step, language, deliveries={}, layoutID="" }: State) {
  useLayoutEffect(measure, [messages, step, deliveries, layoutID])
  return <>{messages.map(({ id, request, reply, timecode, parts }, index) =>
    <article data-id={id} data-layout={layoutID} key={id}>
      {request && <Message from="user">
        {timecode && <time title={language.startsWith("zh") ? "发送时的播放头" : "Playhead when sent"}>{timecode}</time>}
        <MessageContent className="request" dir="auto">{request.split(/(@【[^】\n]+】)/g).map((part,i) =>
          i % 2 ? <span className="mention" key={i}><span>@</span>{part.slice(2,-1)}</span> : part)}</MessageContent>
      </Message>}
      {(parts ?? [{text:reply,slot:undefined}]).map(({text,slot},i) =>
        slot && deliveries[slot] != null
          ? <div key={slot} className="delivery" data-owner={slot} aria-hidden="true" style={{height:deliveries[slot]}}/>
          : text ? <Message key={i} from="assistant"><MessageContent className="response" dir="auto"><AgentMarkdown text={text}/></MessageContent></Message> : null
      )}
      {index === messages.length - 1 && step && !reply &&
        <Message from="assistant"><ThinkingLoader variant="plain" size="sm" phases={[step]} phase={0}/></Message>}
      {deliveries[id] != null && <div className="delivery" data-owner={id} aria-hidden="true" style={{height:deliveries[id]}}/>}
    </article>)}</>
}

window.renderConversation = (state: State) => {
  for (const [name, value] of Object.entries(state.colors)) dialog.style.setProperty("--"+name,value)
  document.documentElement.lang = state.language
  dialog.toggleAttribute("data-reduce", state.reduce)
  root.render(<Thread {...state}/>)
}
new ResizeObserver(measure).observe(dialog)
