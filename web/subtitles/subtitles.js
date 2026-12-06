// OBS subtitles source: shows Live Subtitles' own overlay (a separate app) on its own,
// so it can be placed anywhere, apart from the image source.
//
// Live Subtitles may not be running (yet). Its overlay page posts
// {app: "live-subtitles", connected} to us once it's connected; until then the frame
// stays invisible (so OBS never shows a browser error page) and is reloaded every few
// seconds. Once loaded, it reconnects to its app by itself.
import { connect } from "/static/common/socket.js";

const frame = document.getElementById("subtitles");
const RETRY_MS = 5000;
let url = null;
let origin = null;
let retry = null;

function load() {
  frame.classList.remove("ready");
  frame.src = url;
  clearTimeout(retry);
  retry = setTimeout(load, RETRY_MS);
}

window.addEventListener("message", (event) => {
  if (event.source !== frame.contentWindow || event.origin !== origin) return;
  if (event.data?.app !== "live-subtitles" || !event.data.connected) return;
  clearTimeout(retry);
  frame.classList.add("ready");
});

// Our own server says where Live Subtitles is (its port can be changed on the setup page).
connect("/ws", {
  onMessage(msg) {
    if (msg.type !== "subtitles" || msg.url === url) return;
    url = msg.url;
    origin = new URL(url).origin;
    load();
  },
});
