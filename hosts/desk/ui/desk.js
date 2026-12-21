window.feeds = {};
const buttons = [...document.querySelectorAll("button")];
const panel = document.querySelector("#panel");
let manual;
const now = () => Math.floor(Date.now()/1000);
const format = (t, options) => new Date(t*1000).toLocaleString("en-US", options);
const clock = t => format(t, {hour:"numeric", minute:"2-digit"});
const day = t => format(t, {weekday:"short"});
function add(tag, text, cls="", parent=panel) {
  const el = document.createElement(tag);
  el.className = cls;
  el.textContent = text;
  parent.append(el);
  return el;
}
function row(name, value) {
  const line = add("div", "", "row");
  add("span", name, "", line);
  add("b", value, "", line);
}
function condition(code) {
  if (code < 4) return ["Clear","Mostly clear","Partly cloudy","Overcast"][code];
  if (code < 50) return "Fog";
  if (code < 60) return "Drizzle";
  if (code < 70) return "Rain";
  if (code < 80) return "Snow";
  return code < 95 ? "Showers" : "Thunderstorms";
}
function render() {
  const t = now();
  if (manual && t - manual.at >= 3600) manual = null;
  const pane = choose(feeds,t,manual);
  buttons.forEach(b => b.setAttribute("aria-pressed", b.textContent === pane));
  document.querySelector("#clock").textContent = clock(t);
  document.querySelector("#date").textContent = format(t,{weekday:"long",month:"short",day:"numeric"});
  panel.replaceChildren();
  const missing = [];
  if (!feeds.deployment || t - feeds.deployment.at > 172800) missing.push("Update overdue");
  function usable(key, label, maxAge) {
    if (fresh(feeds[key],t,maxAge)) return true;
    missing.push(label + (feeds[key] ? " stale" : " offline"));
    return false;
  }
  const cal = usable("calendar","Calendar",900);
  const wx = usable("weather","Weather",3600);
  function departures(key, title, count) {
    add("h2",title);
    if (!usable(key,key === "bart" ? "BART" : "Muni",180)) return row("Awaiting live times","");
    const rows = feeds[key].rows.filter(v=>v.at>=t).slice(0,count);
    if (!rows.length) row("No predictions","");
    rows.forEach(v=>row(v.name, v.at-t<60 ? "Due" : Math.floor((v.at-t)/60)+" min"));
  }
  if (pane === "Transit") {
    departures("bart","BART  /  North & East Bay",3);
    departures("muni","Muni "+(feeds.muni?.route || "")+"  /  Westbound",2);
  } else if (pane === "Calendar") {
    add("h2","Upcoming  /  Google Calendar");
    const rows = cal ? feeds.calendar.rows.filter(e=>e.at>=t).slice(0,5) : [];
    if (!rows.length) row(cal ? "No timed events in the next week" : "Awaiting calendar","");
    rows.forEach(e=>row(e.name,(day(e.at)===day(t) && e.at-t<86400 ? "" : day(e.at)+" ")+clock(e.at)));
  } else if (wx) {
    const w = feeds.weather;
    add("div",w.temp+"°  "+condition(w.code),"hero");
    const rain = remaining(w.hours,t).find(h=>h.rain>0);
    row(rain ? "Rain forecast" : "No rain forecast today",rain ? (rain.at-3600<=t?"This hour":clock(rain.at-3600)):"");
    add("h2","Hourly  /  °F and precipitation chance");
    const hours = add("div","","hours");
    w.hours.filter(h=>h.at>t).slice(0,5).forEach(h=>{
      const col = add("div","","",hours);
      add("small",format(h.at,{hour:"numeric"}),"",col);
      add("b",h.temp+"°","",col);
      add("small",h.chance+"%","",col);
    });
  } else row("Awaiting forecast","");
  const footer = document.querySelector("#status");
  footer.replaceChildren();
  add("span", manual ? "Auto at "+clock(manual.at+3600) : "Auto","",footer);
  add("span", missing.join(" · ") || (pane==="Weather"?"Open-Meteo":pane==="Transit"?"BART · 511 SF Bay":"Google Calendar"),missing.length?"warn":"",footer);
}
buttons.forEach(b => b.onclick = () => {
  manual = {pane:b.textContent,at:now()};
  render();
});
function load() {
  for (const key of ["bart","muni","calendar","weather","deployment"]) {
    const script = document.createElement("script");
    script.src = "file:///run/desk-data/"+key+".js?"+now();
    script.onload = script.onerror = () => {script.remove(); render();};
    document.head.append(script);
  }
}
render();
load();
setInterval(load,10000);
setInterval(render,1000);
