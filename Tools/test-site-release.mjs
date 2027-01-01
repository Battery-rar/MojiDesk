import {readFileSync} from "node:fs";
import vm from "node:vm";
import assert from "node:assert/strict";

const html=readFileSync(new URL("../site/index.html", import.meta.url), "utf8");
const source=html.match(/<script>([\s\S]+?)<\/script>/)?.[1];
assert.ok(source, "release script exists");
const base="https://github.com/Battery-rar/MojiDesk";
const asset={name:"MojiDeck-macOS.zip",browser_download_url:base+"/releases/download/v1.0.0/MojiDeck-macOS.zip",size:1048576};
const response=(value)=>({ok:true,status:200,json:()=>Promise.resolve(value)});
async function check(result, expected) {
  const button={href:base+"/releases",textContent:"initial"};
  const status={textContent:"initial",append(){}};
  const document={getElementById:(id)=>id==="download"?button:status,createElement:()=>({})};
  vm.runInNewContext(source,{document,fetch:()=>Promise.resolve(result),Number});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(button.href, expected);
  assert.notEqual(status.textContent,"initial");
}
await check(response({tag_name:"v1.0.0",assets:[asset]}),asset.browser_download_url);
await check(response({tag_name:"v1.0.0",assets:[]}),base+"/releases/latest");
await check(response({tag_name:"v1.0.0",assets:[{...asset,browser_download_url:"https://example.invalid/dl"}]}),base+"/releases/latest");
await check({ok:false,status:404},base+"/releases");
await check({ok:false,status:403},base+"/releases");
await check(response({tag_name:"v1.0.0",draft:true,assets:[asset]}),base+"/releases");
await check(response({tag_name:"v1.0.0",prerelease:true,assets:[asset]}),base+"/releases");
console.log("7 release page cases passed");
