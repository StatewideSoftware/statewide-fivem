import { clampRect, defaultRect } from "./rect.js";
import { CODE_TIMEOUT_MS, EXPIRED, HIDDEN, LOAD_TIMEOUT_MS, MUGSHOT, READY, RESUME, RESUME_TIMEOUT_MS, approvalExpiry, isApprovalCode, isCloseKey, isFrameMessage, isGameMessage, isSignInUrl, keepMs, mugshotSsn, startScale, stepScale, tokenMessage } from "./frame.js";

const resource = typeof window.GetParentResourceName === "function" ? window.GetParentResourceName() : "statewide";
const $ = (id) => document.getElementById(id);
const tablet = $("tablet");
const frame = $("frame");
let rect = null;
let scale = 1;
let configuredScale = "auto";
let expectedOrigin = null;
let live = false;
let timer = 0;
let idle = 0;
let waitCode = 0;
let keep = 0;
let closeKey = null;
let token = null;
let link = null;
let approvalLabels = { code: "Code", expires: "Expires %s" };
let generic = {
  code: "error",
  title: "The CAD could not sign you in",
  next: "Close the tablet and try again in a moment. If it keeps failing, tell a server admin.",
};
let timeout = {
  code: "frame_timeout",
  title: "The MDT did not load",
  next: "Close the tablet and try again. If it keeps happening, tell a server admin.",
};

function post(name, body) {
  return fetch(`https://${resource}/${name}`, {
    method: "POST",
    headers: { "Content-Type": "application/json; charset=UTF-8" },
    body: JSON.stringify(body ?? {}),
  }).catch(() => {});
}

function place(r) {
  rect = clampRect(r, window.innerWidth, window.innerHeight);
  Object.assign(tablet.style, { left: `${rect.x}px`, top: `${rect.y}px`, width: `${rect.w}px`, height: `${rect.h}px` });
}

function applyScale(s) {
  scale = s;
  Object.assign(frame.style, { width: `${100 / s}%`, height: `${100 / s}%`, transform: `scale(${s})` });
}

function showStatus(kind) {
  $("status").hidden = kind === "frame";
  $("loading").hidden = kind !== "loading";
  $("error").hidden = kind !== "error";
  $("approval").hidden = kind !== "approval";
  frame.hidden = kind !== "frame";
}

function stopFrame() {
  clearTimeout(timer);
  clearTimeout(idle);
  clearTimeout(waitCode);
  expectedOrigin = null;
  live = false;
  token = null;
  link = null;
  frame.src = "about:blank";
}

function requestCode() {
  stopFrame();
  showStatus("loading");
  waitCode = setTimeout(() => handlers.error(generic), CODE_TIMEOUT_MS);
  post("code");
}

function resume() {
  showStatus("frame");
  frame.contentWindow?.postMessage({ type: RESUME }, expectedOrigin);
  clearTimeout(timer);
  timer = setTimeout(requestCode, RESUME_TIMEOUT_MS);
}

function hide() {
  tablet.hidden = true;
  clearTimeout(timer);
  if (!live) {
    stopFrame();
    showStatus("loading");
    return;
  }
  frame.contentWindow?.postMessage({ type: HIDDEN }, expectedOrigin);
  clearTimeout(idle);
  if (keep > 0) idle = setTimeout(unload, keep);
}

function unload() {
  if (!tablet.hidden) return;
  stopFrame();
  showStatus("loading");
}

function close() {
  hide();
  post("close");
}

const handlers = {
  open(m) {
    const l = m.labels ?? {};
    if (typeof l.title === "string") $("tablet-title").textContent = l.title;
    if (typeof l.reset === "string") $("reset").textContent = l.reset;
    if (typeof l.close === "string") $("close").textContent = l.close;
    for (const id of ["smaller", "larger"]) {
      if (typeof l[id] === "string") {
        $(id).title = l[id];
        $(id).setAttribute("aria-label", l[id]);
      }
    }
    if (typeof l.loading === "string") $("loading").textContent = l.loading;
    if (typeof l.timeoutTitle === "string") timeout = { ...timeout, title: l.timeoutTitle };
    if (typeof l.timeoutNext === "string") timeout = { ...timeout, next: l.timeoutNext };
    if (typeof l.genericTitle === "string") generic = { ...generic, title: l.genericTitle };
    if (typeof l.genericNext === "string") generic = { ...generic, next: l.genericNext };
    for (const [id, key] of [
      ["approval-cancel", "cancel"],
      ["approval-tag", "approvalTag"],
      ["approval-title", "approvalTitle"],
      ["approval-next", "approvalNext"],
    ]) {
      if (typeof l[key] === "string") $(id).textContent = l[key];
    }
    if (typeof l.approvalCode === "string") approvalLabels = { ...approvalLabels, code: l.approvalCode };
    if (typeof l.approvalExpires === "string") approvalLabels = { ...approvalLabels, expires: l.approvalExpires };
    closeKey = typeof m.key === "string" ? m.key : null;
    keep = keepMs(m.keepMinutes);
    clearTimeout(idle);
    configuredScale = m.scale;
    place(m.rect);
    applyScale(startScale(m.scale, m.savedScale, window.innerHeight));
    tablet.hidden = false;
    if (live) resume();
    else requestCode();
    $("close").focus();
  },
  url(m) {
    const valid = isSignInUrl(m.url);
    const opens = valid && new URL(m.url).pathname === "/auth/game/open";
    const tokenOk = m.token === undefined || m.token === null ? !opens : tokenMessage(m.token, null) !== null;
    const linkOk = !opens || "link" in (tokenMessage(m.token, m.link) ?? {});
    if (!valid || !tokenOk || !linkOk) return handlers.error({ code: "error", title: "The CAD sent an invalid sign-in link", next: "Tell a server admin." });
    stopFrame();
    token = m.token ?? null;
    link = opens ? m.link : null;
    expectedOrigin = new URL(m.url).origin;
    frame.src = m.url;
    timer = setTimeout(() => handlers.error(timeout), LOAD_TIMEOUT_MS);
  },
  approval(m) {
    if (!isApprovalCode(m.code)) return handlers.error({ code: "error", title: "The CAD sent an invalid sign-in code", next: "Tell a server admin." });
    stopFrame();
    const pin = $("approval-pin");
    pin.textContent = m.code;
    pin.setAttribute("aria-label", `${approvalLabels.code} ${m.code.split("").join(" ")}`);
    $("approval-expires").textContent = approvalExpiry(approvalLabels.expires, m.expiresIn, Date.now());
    showStatus("approval");
    $("close").focus();
  },
  error(m) {
    stopFrame();
    $("error-code").textContent = String(m.code ?? "error");
    $("error-title").textContent = String(m.title ?? "");
    $("error-next").textContent = String(m.next ?? "");
    showStatus("error");
    $("close").focus();
  },
  drop() {
    if (tablet.hidden) {
      stopFrame();
      showStatus("loading");
    } else requestCode();
  },
  close: hide,
};

window.addEventListener("message", (e) => {
  if (e.source === frame.contentWindow) {
    if (isFrameMessage(e.data, e.origin, expectedOrigin, READY)) {
      const handover = tokenMessage(token, link);
      if (handover) frame.contentWindow?.postMessage(handover, expectedOrigin);
      link = null;
      clearTimeout(timer);
      live = true;
      if (!tablet.hidden) {
        showStatus("frame");
        post("shown");
      }
    } else if (isFrameMessage(e.data, e.origin, expectedOrigin, EXPIRED)) {
      if (tablet.hidden) stopFrame();
      else requestCode();
    } else if (live && isFrameMessage(e.data, e.origin, expectedOrigin, MUGSHOT)) {
      const ssn = mugshotSsn(e.data);
      if (ssn) post("mugshot", { ssn });
    }
    return;
  }
  if (!isGameMessage(e.data, e.source, e.origin, window)) return;
  if (Object.hasOwn(handlers, e.data.type)) handlers[e.data.type](e.data);
});

window.addEventListener("keydown", (e) => {
  if (isCloseKey(e.key, closeKey) && !tablet.hidden) close();
});

$("close").addEventListener("click", close);
$("approval-cancel").addEventListener("click", () => {
  hide();
  post("cancel");
});
$("reset").addEventListener("click", () => {
  place(defaultRect(window.innerWidth, window.innerHeight));
  applyScale(startScale(configuredScale, null, window.innerHeight));
  post("rect", { reset: true });
});

for (const [id, direction] of [
  ["smaller", -1],
  ["larger", 1],
]) {
  $(id).addEventListener("click", () => {
    applyScale(stepScale(scale, direction));
    post("scale", { scale });
  });
}

function track(handle, onMove) {
  handle.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 || e.target.closest("button")) return;
    e.preventDefault();
    const start = { px: e.clientX, py: e.clientY, ...rect };
    handle.setPointerCapture(e.pointerId);
    tablet.classList.add("moving");
    const move = (ev) => place(onMove(start, ev.clientX - start.px, ev.clientY - start.py));
    const up = () => {
      handle.removeEventListener("pointermove", move);
      handle.removeEventListener("pointerup", up);
      handle.removeEventListener("pointercancel", up);
      tablet.classList.remove("moving");
      post("rect", rect);
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", up);
    handle.addEventListener("pointercancel", up);
  });
}

track($("bar"), (s, dx, dy) => ({ x: s.x + dx, y: s.y + dy, w: s.w, h: s.h }));
track($("grip"), (s, dx, dy) => ({ x: s.x, y: s.y, w: s.w + dx, h: s.h + dy }));

window.addEventListener("resize", () => {
  if (rect) place(rect);
});
