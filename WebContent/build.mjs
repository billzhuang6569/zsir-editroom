import { build } from "esbuild"
import { readFileSync, readdirSync, writeFileSync } from "node:fs"

// A local, immutable resource for both the Xcode and swiftc targets. No runtime CDN.
const read = path => readFileSync(path,"utf8")
async function bundle(entry,template,resource,notice="") {
const result = await build({ entryPoints:[entry],bundle:true,write:false,metafile:true,
    minify:true,format:"iife",target:"safari17",legalComments:"inline",jsx:"automatic" })
const packages = new Set(Object.keys(result.metafile.inputs).filter(x=>x.startsWith("node_modules/")).map(x=>x.split("/")[1]))
const licenses = [...packages].sort().map(name=>{
    const dir="node_modules/"+name+"/"
    const file=readdirSync(dir).find(f=>/^licen[cs]e/i.test(f))
    const pkg=JSON.parse(read(dir+"package.json"))
    if(!file || !["MIT","ISC","BSD-2-Clause","BSD-3-Clause","Apache-2.0"].includes(pkg.license)) throw Error(name)
    return [name,pkg.version,pkg.license,read(dir+file)].join("\n")
}).join("\n\n")
const code=result.outputFiles[0].text.replace(/<\/script/ig,"<\\/script")
writeFileSync("../Editroom/Resources/"+resource+".html",
    read(template).replace("/*WORKSPACE*/",()=>read("workspace.css")).replace("/*BUNDLE*/",()=>code)+"\n<!--\n"+(notice+licenses).replaceAll("--","- -")+"\n-->\n")
}
await bundle("editor.js","template.html","ContentEditor")
await bundle("conversation.tsx","conversation.html","AgentConversation",read("AffectUI-LICENSE.txt")+"\n\n"+read("AI-Elements-LICENSE.txt")+"\n\n")
