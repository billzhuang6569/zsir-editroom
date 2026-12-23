// Adapted from Vercel AI Elements, packages/elements/src/message.tsx.
// Copyright 2023 Vercel, Inc. Apache-2.0. See AI-Elements-LICENSE.txt.
// Scoped CSS replaces Tailwind and cn, and no message may render raw HTML.
import type { HTMLAttributes } from "react"

type MessageProps = HTMLAttributes<HTMLDivElement> & { from: "user" | "assistant" }

export const Message = ({ className = "", from, ...props }: MessageProps) => (
  <div className={["message", from === "user" ? "is-user" : "is-assistant", className].join(" ")} {...props}/>
)

export const MessageContent = ({ children, className = "", ...props }: HTMLAttributes<HTMLDivElement>) => (
  <div className={["message-content", className].join(" ")} {...props}>{children}</div>
)
