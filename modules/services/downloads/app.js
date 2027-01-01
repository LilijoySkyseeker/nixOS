"use strict";
const $ = s => document.querySelector(s);
const cards = new Map();
let filter = "all", latest, revision = 0, requestID, chosen;
const states = {choose:"Choose files",ready:"Ready",failed:"Needs attention"};
function text(tag, value) {
  const el = document.createElement(tag);
  el.textContent = value;
  return el;
}
function size(n) {
  let i = 0;
  while (n >= 1024 && i < 5) { n /= 1024; i++; }
  return n.toLocaleString(undefined,{maximumFractionDigits:i ? 1 : 0}) + " " + ["B","KiB","MiB","GiB","TiB","PiB"][i];
}
function eta(s) {
  if (s < 60) return Math.ceil(s)+" sec";
  if (s < 3600) return Math.ceil(s/60)+" min";
  return Math.floor(s/3600)+" h "+Math.floor(s%3600/60)+" min";
}
function notice(message, error=false) {
  const node = $("#notice");
  node.textContent = message;
  node.hidden = !message;
  node.classList.toggle("error", error);
}
async function request(path="", body) {
  const r = await fetch("/api"+path, {method:body?"POST":"GET",signal:AbortSignal.timeout(15000),
    headers:body?{"Content-Type":"application/json","X-Downloads":"1"}:{},body:JSON.stringify(body)});
  const result = await r.json().catch(()=>({error:"Homelab didn’t return an answer."}));
  if (!r.ok || result.error) throw Error(result.error || "Could not reach Homelab.");
  return result;
}
function button(action,label,primary=false) {
  const b = text("button",label);
  b.dataset.action = action;
  if (primary) b.className = "primary";
  return b;
}
function actions(j) {
  if (j.state === "choose") return [button("files","Choose files",true),button("cancel","Cancel")];
  if (j.published) {
    const a = [button("files","Location & files")];
    if (j.kind === "torrent")
      a.push(["ready","failed"].includes(j.state)?button("seed","Recheck & seed"):button("stop","Stop seeding"));
    if (j.owner) a.push(j.shared?button("unshare","Stop sharing"):button("share","Share with agents"));
    if (["ready","failed"].includes(j.state)) a.push(button("forget","Clear entry"));
    return a;
  }
  const paused = ["paused","failed"].includes(j.state);
  const a = [paused?button("resume", j.state==="paused"?"Resume":"Retry",true):button("pause","Pause")];
  if (paused && j.kind==="http" && j.done && !j.finishing) a.push(button("restart","Restart from zero"));
  a.push(button("cancel","Cancel"));
  return a;
}
function update(j, category) {
  let node = cards.get(j.id);
  if (!node) {
    node = $("#card").content.firstElementChild.cloneNode(true);
    node.dataset.id = j.id;
    cards.set(j.id,node);
  }
  const find = s => node.querySelector(s);
  node.classList.toggle("attention",category==="attention");
  find("h2").textContent = j.name;
  find(".state").textContent = states[j.state] || j.state[0].toUpperCase()+j.state.slice(1);
  find(".origin").textContent = [j.kind==="http"?"Direct":"BitTorrent",j.owner?(j.shared?"Shared with agents":"Personal"):"Agent",j.id].join(" · ");
  const progress = find("progress");
  progress.hidden = Boolean(j.published) || j.state==="choose";
  if (j.length) progress.value = j.done/j.length; else progress.removeAttribute("value");
  find(".size").textContent = (j.published || j.state==="choose") ? size(j.length) :
    size(j.done)+(j.length?" of "+size(j.length)+" · "+Math.floor(100*j.done/j.length)+"%":"");
  find(".rate").textContent = j.speed ? size(j.speed)+"/s"+(j.length>j.done?" · "+eta((j.length-j.done)/j.speed)+" left":"") :
    j.up_speed?"↑ "+size(j.up_speed)+"/s":"";
  find(".extra").textContent = j.kind==="torrent" && j.state!=="choose" ?
    j.peers+" peers · "+size(j.uploaded)+" uploaded"+(j.length?" · ratio "+(j.uploaded/j.length).toFixed(2):""):"";
  find(".message").textContent = j.message || "";
  const signature = [j.state,j.shared,!!j.published,!!j.done].join();
  if (node.dataset.signature !== signature) {
    find(".actions").replaceChildren(...actions(j));
    node.dataset.signature = signature;
  }
  return node;
}
function display() {
  if (!latest) return;
  const {jobs,vpn,free,reserve} = latest;
  $("#vpn").textContent = "Mullvad "+vpn;
  $("#vpn").classList.toggle("good",vpn==="verified");
  $("#space").textContent = size(free)+" free on bulk";
  $("#space").title = "Keep "+size(reserve)+" free. The download account has a 1 TiB quota.";
  const shown = [];
  for (const j of jobs) {
    const category = ["failed","choose","paused"].includes(j.state)?"attention":j.published?"ready":"active";
    if (filter==="all" || category===filter || (filter==="active" && j.state==="seeding")) shown.push(update(j,category));
  }
  const list = $("#jobs");
  for (const [id,node] of cards) if (!jobs.some(j=>j.id===id)) {node.remove();cards.delete(id);}
  if (list.children.length!==shown.length || shown.some((el,i)=>el!==list.children[i])) list.replaceChildren(...shown);
  $("#empty").hidden = shown.length>0;
  $("#empty").textContent = jobs.length?"No downloads in this view.":"The queue is empty. Add a link or a torrent above.";
}
async function refresh() {
  const ticket = ++revision;
  try {
    const data = await request();
    if (ticket!==revision) return;
    latest = data;
    display();
  } catch {
    if (ticket===revision) {
      $("#vpn").textContent = "Offline · last known queue";
      $("#vpn").classList.remove("good");
      $("#space").textContent = "Reconnecting…";
    }
  }
}
function setFilter(next) {
  filter = next;
  for (const tab of document.querySelectorAll("nav button")) tab.setAttribute("aria-pressed",String(filter===tab.dataset.filter));
  display();
}
function picked() {
  const file = $("#torrent").files[0];
  $("#picked").hidden = !file;
  $("#picked strong").textContent = file?.name || "";
  $("#source").disabled = !!file;
  $("#paste").disabled = !!file;
}
// Firefox Android has no web share target. Never inspect the clipboard
// on page load, and never submit pasted text without a separate user action.
const source = $("#source");
function fillLink(value) {
  source.value = value.trim();
  requestID = null;
  source.focus();
  notice("");
}
$("#paste").onclick = async ()=>{
  try {
    const value = await navigator.clipboard.readText();
    if (value.trim()) return fillLink(value);
  } catch { /* Fall through to Firefox's native paste menu. */ }
  source.focus();
  source.select();
  notice("Paste the link into the highlighted field. On a phone, touch and hold to open Paste.");
};
document.addEventListener("paste",e=>{
  if (source.disabled || $("dialog[open]") || e.target.matches("input,textarea,[contenteditable]")) return;
  const value = e.clipboardData?.getData("text/plain").trim() || "";
  if (!/^(https?:\/\/|magnet:)/i.test(value)) return;
  e.preventDefault();
  fillLink(value);
});
source.onkeydown = e=>{
  if (e.key==="Enter" && !e.shiftKey && !e.isComposing) {
    e.preventDefault();
    $("#add").requestSubmit();
  }
};
$("#browse").onclick = ()=>$("#torrent").click();
$("#torrent").onchange = picked;
$("#picked button").onclick = ()=>{ $("#torrent").value=""; requestID=null; picked(); };
$("#add").oninput = ()=>{requestID=null;};
$("#add").onsubmit = async e => {
  e.preventDefault();
  const file = $("#torrent").files[0];
  if (!file && !$("#source").value.trim()) return notice("Paste a link or choose a torrent file.",true);
  if (file && file.size>4194304) return notice("Torrent metadata must fit in 4 MiB.",true);
  requestID ??= crypto.randomUUID();
  const body = {action:"add",key:requestID,pick:$("#pick").checked,sha256:$("#hash").value};
  $("#submit").disabled = true;
  try {
    if (file) {
      const bytes = new Uint8Array(await file.arrayBuffer());
      let binary = "";
      for (let i=0;i<bytes.length;i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192));
      body.torrent = btoa(binary);
    } else body.source = $("#source").value.trim();
    const job = await request("",body);
    $("#add").reset();
    $("#source").value = "";
    requestID = null;
    picked();
    setFilter("all");
    notice("Saved on Homelab · "+job.id+". You can close this page.");
    await refresh();
    if (job.state==="choose") await showFiles(job.id);
  } catch (err) {
    notice("Submission unconfirmed. "+err.message+" Retry here with the same link.",true);
  } finally { $("#submit").disabled = false; }
};
async function showFiles(id) {
  chosen = await request("/"+id);
  const pick = chosen.state==="choose";
  $("#files h2").textContent = pick?"Choose files":chosen.name;
  $("#folder").textContent = pick?"Select one or more files.":"~/storage-bulk/Downloads/"+chosen.published+"/";
  $("#select").hidden = !pick;
  $("#choices").replaceChildren(...(pick?[button("all","All"),button("none","None")]:[button("copy","Copy PC path")]));
  $("#items").replaceChildren(...chosen.files.map(f=>{
    const line = text(pick?"label":"div",f.path);
    if (pick) {
      const box = document.createElement("input");
      box.type="checkbox"; box.value=f.index; box.checked=true;
      line.prepend(box);
    }
    line.append(text("small",size(f.size)));
    return line;
  }));
  $("#files").showModal();
}
$("#choices").onclick = async e=>{
  const action = e.target.dataset.action;
  if (!action) return;
  if (action==="copy") {
    try {await navigator.clipboard.writeText($("#folder").textContent); e.target.textContent="Copied";}
    catch {e.target.textContent="Select the path above";}
  } else for (const box of document.querySelectorAll("#items input")) box.checked = action==="all";
};
$("#select").onclick = async ()=>{
  const files = Array.from(document.querySelectorAll("#items input:checked"),b=>Number(b.value));
  if (!files.length) return alert("Select at least one file.");
  try {await request("",{action:"select",id:chosen.id,files}); $("#files").close(); await refresh();}
  catch(err) {alert(err.message);}
};
const confirmText = {
  cancel:"Cancel the download and discard partial files?",
  restart:"Discard the partial file and start from zero?",
  share:"Allow agents to read the completed files? Your original link stays private.",
  forget:"Clear the job history? The files will remain. You’ll need the original torrent to seed again."
};
async function confirmAction(action,label,id) {
  const box = $("#confirm");
  box.querySelector("h2").textContent = latest.jobs.find(j=>j.id===id)?.name || id;
  box.querySelector("p").textContent = confirmText[action];
  box.querySelector(".primary").textContent = label;
  box.returnValue = "no";
  box.showModal();
  return new Promise(resolve=>box.addEventListener("close",()=>resolve(box.returnValue==="yes"),{once:true}));
}
$("#jobs").onclick = async e=>{
  const action = e.target.dataset.action;
  if (!action) return;
  const id = e.target.closest("article").dataset.id;
  if (confirmText[action] && !await confirmAction(action,e.target.textContent,id)) return;
  try {
    if (action==="files") return await showFiles(id);
    notice("");
    await request("",{action,id}); await refresh();
  } catch (err) {notice(err.message,true);}
};
$("nav").onclick = e=>{if(e.target.dataset.filter) setFilter(e.target.dataset.filter);};
$("#settings").onclick = ()=>{
  if (!latest) return;
  for (const [key,value] of Object.entries(latest.limits)) $("#limit-form").elements[key].value = value;
  $("#limits").showModal();
};
$("#limit-form").onsubmit = async e=>{
  e.preventDefault();
  const body = {action:"limits"};
  for (const [key,value] of new FormData(e.target)) body[key] = Number(value);
  try {await request("",body); $("#limits").close(); await refresh();}
  catch(err) {alert(err.message);}
};
for (const b of document.querySelectorAll("[data-close]")) b.onclick = ()=>b.closest("dialog").close();
if (location.pathname==="/share") history.replaceState(null,"","/");
if ($("#source").value) $("#source").focus();
document.addEventListener("visibilitychange",()=>{ if (!document.hidden) refresh(); });
async function poll() {if(!document.hidden) await refresh();setTimeout(poll,2500);}
poll();
