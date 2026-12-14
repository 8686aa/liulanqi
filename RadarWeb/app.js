// ---- geometry.js (inlined, no ES module) ----
const pointOf = value => value && Number.isFinite(value.x) && Number.isFinite(value.y);

function resolveTransform(frame, map) {
  if (!frame || !map) return null;
  const supplied = frame.mapTransform;
  const transform = supplied?.version === 1 ? supplied : frame.worldOriginValid ? {
    origin: frame.worldOrigin,
    center: map.center,
    extent: map.extent,
    rotationType: map.rotationType
  } : null;
  if (!transform || !pointOf(transform.origin) || !pointOf(transform.center) || !pointOf(transform.extent) ||
      transform.extent.x <= 1 || transform.extent.y <= 1 || ![0, 1, 2].includes(transform.rotationType)) return null;
  return transform;
}

function projectWorld(position, transform) {
  if (!pointOf(position) || !transform) return null;
  let u = .5 + (position.x + transform.origin.x - transform.center.x) / (2 * transform.extent.x);
  let v = .5 + (position.y + transform.origin.y - transform.center.y) / (2 * transform.extent.y);
  if (transform.rotationType === 1) [u, v] = [1 - v, u];
  if (transform.rotationType === 2) [u, v] = [v, 1 - u];
  return { u, v };
}

function projectHeading(degrees, transform) {
  const radians = Number.isFinite(degrees) ? degrees * Math.PI / 180 : 0;
  let x = Math.cos(radians) / transform.extent.x;
  let y = Math.sin(radians) / transform.extent.y;
  if (transform.rotationType === 1) [x, y] = [-y, x];
  if (transform.rotationType === 2) [x, y] = [y, -x];
  return Math.atan2(y, x);
}

function distanceMeters(a, b) {
  if (!pointOf(a) || !pointOf(b)) return 0;
  return Math.hypot(a.x - b.x, a.y - b.y, (a.z || 0) - (b.z || 0)) / 100;
}

// ---- app.js (offline build) ----

const $ = id => document.getElementById(id);
const canvas = $("radar");
const context = canvas.getContext("2d");
const stage = $("map-stage");
const palette = ["#dcdcdc", "#64ff64", "#46aaff", "#b450ff", "#ffd732", "#ff4646"];
const state = {
  maps: [], images: new Map(), map: null, room: "", socket: null,
  reconnectTimer: null, reconnectAttempt: 0, closed: true, publisherOnline: false, inGame: false, csrfToken: "",
  frame: null, previousPlayers: new Map(), receivedAt: 0, interpolationMs: 33,
  width: 0, height: 0, zoom: 1, panX: 0, panY: 0, fit: 1,
  follow: false, selected: "", hits: [], pointers: new Map(), drag: null,
  lastListAt: 0, lastUiAt: 0, markerSize: 28, viewId: "self",
  localMode: false
};

function setText(id, text) {
  if ($(id).textContent !== text) $(id).textContent = text;
}

function toast(text) {
  setText("toast", text);
  $("toast").classList.add("visible");
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => $("toast").classList.remove("visible"), 2000);
}

function viewPlayer() {
  const players = state.frame?.players || [];
  return players.find(player => player.id === state.viewId && (player.isMe || player.isTeammate)) || players.find(player => player.isMe);
}

function isCurrentView(player) {
  return player.id === viewPlayer()?.id;
}

// 房主 = 发布端本人（isMe / id="self"）。高低差固定以房主为基准，
// 不随"视角选择"切换，避免切到队友后数值含义漂移。
function hostPlayer() {
  const players = state.frame?.players || [];
  return players.find(player => player.isMe) || null;
}

function playerName(player) {
  return player.isMe ? "发布端" : player.roleName || "干员";
}

// 高低差：z 是 UE 世界坐标的竖直分量，单位厘米。
// 返回相对房主的米制高差，正数表示敌人比房主高。
function elevationMeters(player, host = hostPlayer()) {
  if (!host || !Number.isFinite(player?.z) || !Number.isFinite(host?.z)) return null;
  return (player.z - host.z) / 100;
}

// 把高差格式化成带箭头的紧凑文本，整数米，例如 "↑21m" / "↓3m" / "＝0"
function elevationLabel(player, host = hostPlayer()) {
  const delta = elevationMeters(player, host);
  if (delta === null) return "";
  // 四舍五入到整数米；不足半米视为同层
  const meters = Math.round(Math.abs(delta));
  if (meters === 0) return "＝0";
  return `${delta > 0 ? "↑" : "↓"}${meters}m`;
}

// 高低差配色：比房主高为暖色（红），低为冷色（蓝），同层用灰
function elevationColor(player, host = hostPlayer()) {
  const delta = elevationMeters(player, host);
  if (delta === null) return "#b2c4c8";
  if (Math.round(Math.abs(delta)) === 0) return "#8fa3a8";
  return delta > 0 ? "#ff9d6e" : "#6fb6ff";
}

function teamColor(player) {
  if (isCurrentView(player)) return "#65e5bb";
  const team = Number.isInteger(player.teamId) ? player.teamId : 0;
  return palette[((team % 6) + 6) % 6];
}

function visible(player) {
  return isCurrentView(player) || (player.isMe || player.isTeammate ? $("show-teammates").checked : $("show-enemies").checked);
}

function fresh(now = performance.now()) {
  // 判定只看快照时间戳。上游的 status 帧不可信：它会在快照仍正常推送时
  // 持续十几秒报 inGame=false / online=false，用它判断会误判成离线。
  return state.frame && now - state.receivedAt < 2200;
}

// 上游会周期性发 inGame=false / mapId=unknown 的坏快照，也偶有几秒无快照空档。
// 判定分两档：fresh(2.2s) 判断"数据是否在流"，renderable(30s) 决定"要不要撤掉画面"。
// 短暂中断时保持最后一帧，标记不消失、地图不回退、缩放不动。
const DISPLAY_STALE_MS = 30000;

function renderable(now = performance.now()) {
  return Boolean(state.frame) && now - state.receivedAt < DISPLAY_STALE_MS;
}

function selectedMap() {
  // 帧缺失、地图未就绪或 mapId=unknown 时保持当前地图，绝不回退到默认地图
  const frameMap = state.frame && state.frame.mapId && state.frame.mapId !== "unknown"
    ? state.maps.find(map => map.id === state.frame.mapId)
    : null;
  if (frameMap) return frameMap;
  if (state.map) return state.map;
  return state.maps[0];
}

function setMap() {
  const map = selectedMap();
  if (state.map?.id === map?.id) return;
  // 只有真正切到另一张地图才重置视角；
  // 同图重连、地图信息暂缺、首帧未到达都保留用户已调好的缩放与平移。
  const switched = Boolean(state.map) && Boolean(map);
  state.map = map;
  if (switched) {
    state.zoom = 1;
    state.panX = state.panY = 0;
    state.selected = "";
    $("selection").hidden = true;
  }
  setText("header-map", map?.name || state.frame?.mapId || "未知地图");
  setText("map-title", map?.name || "未知地图");
  if (map && !state.images.has(map.id)) {
    const image = new Image();
    image.onload = () => { resize(); applyPendingView(); };
    image.onerror = () => toast("地图图片加载失败");
    image.src = map.image;
    state.images.set(map.id, image);
  }
  resize();
}

function resize() {
  const bounds = stage.getBoundingClientRect();
  state.width = bounds.width;
  state.height = bounds.height;
  const ratio = Math.min(window.devicePixelRatio || 1, 2);
  canvas.width = Math.max(1, Math.round(bounds.width * ratio));
  canvas.height = Math.max(1, Math.round(bounds.height * ratio));
  context.setTransform(ratio, 0, 0, ratio, 0, 0);
  const image = state.images.get(state.map?.id);
  if (image?.naturalWidth) state.fit = Math.min(bounds.width / image.naturalWidth, bounds.height / image.naturalHeight) * .98;
}

function imageLayout() {
  const image = state.images.get(state.map?.id);
  if (!image?.naturalWidth) return null;
  const scale = state.fit * state.zoom;
  const width = image.naturalWidth * scale;
  const height = image.naturalHeight * scale;
  return { image, width, height, x: (state.width - width) / 2 + state.panX, y: (state.height - height) / 2 + state.panY };
}

function pointOnCanvas(player, transform, layout) {
  const uv = projectWorld(player, transform);
  if (!uv || uv.u < 0 || uv.v < 0 || uv.u > 1 || uv.v > 1) return null;
  return { x: layout.x + uv.u * layout.width, y: layout.y + uv.v * layout.height };
}

function changeZoom(value, x = state.width / 2, y = state.height / 2) {
  const next = Math.min(12, Math.max(.5, value));
  const ratio = next / state.zoom;
  state.panX = (state.panX + state.width / 2 - x) * ratio + x - state.width / 2;
  state.panY = (state.panY + state.height / 2 - y) * ratio + y - state.height / 2;
  state.zoom = next;
}

function centerPlayer(player, transform) {
  const layout = imageLayout();
  const point = layout && pointOnCanvas(player, transform, layout);
  if (!point) return;
  state.panX += state.width / 2 - point.x;
  state.panY += state.height / 2 - point.y;
}

function selectPlayer(id, center = false) {
  state.selected = id;
  const player = state.frame?.players.find(item => item.id === id);
  if (!player) { $("selection").hidden = true; return; }
  const viewRef = viewPlayer();
  setText("selected-name", playerName(player));
  setText("selected-detail", `${player.teamId >= 0 ? player.teamId + " 队 · " : ""}${Math.round(distanceMeters(player, viewRef))} 米 · ${player.status === 1 ? "倒地" : player.isTeammate ? "队友" : "敌方"}`);
  $("selection").hidden = false;
  if (center) centerPlayer(player, resolveTransform(state.frame, state.map));
}

function setFollow(enabled) {
  state.follow = enabled;
  $("locate-self").setAttribute("aria-pressed", String(enabled));
}

function updateConnection() {
  // live：严格 2.2 秒，判断数据是否真在流；
  // shown：宽松 30 秒，决定要不要撤掉已有画面。
  // 分开之后，短暂空档只会让状态文字轻微变化，画面与缩放不动。
  const live = fresh();
  const shown = renderable();
  // 内置离线页：没有实时帧时进入「本地地图预览」，不再卡在「正在连接」。
  // 若 127.0.0.1:4399 数据源可用，openSocket 收到快照后 live 变 true，自动切回实时。
  const local = state.localMode && !live;
  const socketOpen = state.socket?.readyState === WebSocket.OPEN;
  let mode = "idle";
  let text = "未连接房间";
  if (state.room) {
    mode = live ? "live" : local ? "local" : socketOpen ? (shown ? "live" : "offline") : "connecting";
    text = live ? `房间 ${state.room} · 实时`
      : local ? "本地地图预览"
      : shown ? `房间 ${state.room} · 保持中`
      : socketOpen ? "等待客户端" : "正在连接";
  }
  $("connection-state").dataset.state = mode;
  setText("connection-text", text);
  setText("update-status", live ? "实时数据已同步"
    : local ? (socketOpen ? "离线预览 · 等待数据推送" : "离线预览 · 可缩放拖动")
    : shown ? "数据暂时中断，保持当前画面" : state.room ? "等待客户端推送" : "等待连接房间");
  setText("map-mode", live ? "实时地图" : "地图预览");
  const matched = state.map && (state.frame?.mapId === state.map.id || state.frame?.mapId === "unknown");
  const projectable = matched && resolveTransform(state.frame, state.map);
  const notice = $("empty-notice");
  // 本地预览直接可用，不弹「等待客户端数据」遮罩
  notice.hidden = Boolean(local || (shown && projectable));
  if (!notice.hidden) {
    const title = !shown ? "等待客户端数据" : !matched ? "等待地图信息" : "等待地图坐标";
    const detail = !shown ? "正在等待客户端更新" : !matched ? "正在等待当前地图信息" : "世界原点有效后将自动显示";
    notice.querySelector("span").textContent = title;
    notice.querySelector("small").textContent = detail;
  }
  setText("zoom-value", `${Math.round(state.zoom * 100)}%`);
  if (shown) {
    const others = (state.frame.players || []).filter(item => !item.isMe);
    const allies = others.filter(item => item.isTeammate).length;
    $("map-counts").replaceChildren();
    for (const [label, count] of [["敌方", others.length - allies], ["队友", allies]]) {
      const line = document.createElement("span");
      line.append(document.createTextNode(label));
      const value = document.createElement("strong");
      value.textContent = count;
      line.append(value);
      $("map-counts").append(line);
    }
  } else $("map-counts").replaceChildren();
}

function updateList() {
  const list = $("player-list");
  const scroll = list.scrollTop;
  const focused = document.activeElement?.dataset.playerId;
  const players = renderable() ? state.frame.players.filter(player => player.isMe || player.isTeammate) : [];
  const viewRef = viewPlayer();
  players.sort((a, b) => Number(Boolean(b.isMe)) - Number(Boolean(a.isMe)) || Number(Boolean(b.isTeammate)) - Number(Boolean(a.isTeammate)) || distanceMeters(a, viewRef) - distanceMeters(b, viewRef));
  setText("player-count", String(players.length));
  const fragment = document.createDocumentFragment();
  for (const player of players) {
    const row = document.createElement("button");
    row.className = `player-row${isCurrentView(player) ? " self selected" : ""}`;
    row.dataset.playerId = player.id;
    row.style.setProperty("--team-color", teamColor(player));
    const team = document.createElement("span");
    team.className = "player-team";
    team.textContent = player.teamId >= 0 ? player.teamId : "?";
    const info = document.createElement("span");
    info.className = "player-info";
    const name = document.createElement("strong");
    name.textContent = playerName(player);
    const note = document.createElement("small");
    note.textContent = player.isMe ? "实时朝向" : `${player.weaponName || "未上报武器"}${player.status === 1 ? " · 倒地" : ""}`;
    info.append(name, note);
    const distance = document.createElement("span");
    distance.className = "player-distance";
    distance.textContent = isCurrentView(player) ? "已选择" : `${Math.round(distanceMeters(player, viewRef))}m`;
    row.append(team, info, distance);
    row.addEventListener("click", () => {
      state.viewId = player.id;
      state.selected = "";
      $("selection").hidden = true;
      setFollow(true);
      updateList();
    });
    fragment.append(row);
  }
  if (!players.length) {
    const empty = document.createElement("p");
    empty.className = "empty-list";
    empty.textContent = state.room ? "等待实时干员数据" : "连接后显示实时干员";
    fragment.append(empty);
  }
  list.replaceChildren(fragment);
  list.scrollTop = scroll;
  if (focused) [...list.querySelectorAll("button")].find(button => button.dataset.playerId === focused)?.focus({ preventScroll: true });
  if (state.selected) selectPlayer(state.selected);
}

function disconnect() {
  state.closed = true;
  clearTimeout(state.reconnectTimer);
  const socket = state.socket;
  state.socket = null;
  socket?.close();
  state.publisherOnline = false;
}

function openSocket() {
  if (state.closed) return;
  const socket = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws/view?room=${state.room}`);
  state.socket = socket;
  socket.onopen = () => {
    if (socket !== state.socket) return;
    state.reconnectAttempt = 0;

  };
  socket.onmessage = event => {
    if (socket !== state.socket) return;
    let message;
    try { message = JSON.parse(event.data); } catch { return; }
    if (message.room !== state.room) return;
    if (message.type === "status") {
      state.publisherOnline = Boolean(message.online);
      state.inGame = Boolean(message.inGame);
      // 实测：上游的 status 会长时间（十几秒）报 inGame=false / online=false，
      // 但同一时刻 snapshot 仍在正常推送（615 帧/90 秒，最大空档 127ms）。
      // 也就是说 status 本身不可信，快照才是真相 —— 判断以快照为准。
      // 这里只记录 status，绝不用它清空画面；画面只由"真的没有快照了"来淘汰。
    }
    if (message.type === "snapshot" && Array.isArray(message.data?.players)) {
      const inGame = message.data.inGame !== false;
      const originOk = message.data.worldOriginValid !== false;
      const hasMap = typeof message.data.mapId === "string" && message.data.mapId && message.data.mapId !== "unknown";
      const usable = inGame && originOk && hasMap;
      if (!usable) {
        // 坏快照：已有画面时只刷新时间戳，不覆盖 frame，避免地图回退/缩放重置。
        // 这样即使上游持续发 unknown 帧，页面也保持上一次有效画面。
        if (state.frame) {
          state.receivedAt = performance.now();
          return;
        }
      }
      const now = performance.now();
      const sameMap = state.frame?.mapId === message.data.mapId &&
        JSON.stringify(state.frame?.worldOrigin) === JSON.stringify(message.data.worldOrigin);
      state.previousPlayers = new Map(sameMap ? state.frame.players.map(player => [player.id, player]) : []);
      state.interpolationMs = Math.max(16, Math.min(100, now - state.receivedAt));
      state.receivedAt = now;
      state.frame = message.data;
      state.publisherOnline = true;
      state.inGame = true;
      setMap();
    }
  };
  socket.onerror = () => {};
  socket.onclose = () => {
    if (socket !== state.socket || state.closed) return;
    state.publisherOnline = false;
    // 内置离线页连不上数据源时不要无限重连：探测若干次后停下来，
    // 需要时点击状态栏的「重新连接」再试（数据源随时可上线）。
    if (state.localMode && state.reconnectAttempt >= 8) return;
    const delay = Math.min(10000, 1000 * 2 ** state.reconnectAttempt++);
    state.reconnectTimer = setTimeout(openSocket, delay);
  };
}

function connect(room) {
  disconnect();
  state.room = room;
  state.frame = null;
  state.previousPlayers.clear();
  state.selected = "";
  state.closed = false;
  state.reconnectAttempt = 0;
  setText("room-code", room);
  $("share-button").disabled = false;
  // 房间号写进 URL 并留存到本地：刷新、复制链接、服务重启后都能自动回到同一房间
  try { history.replaceState(null, "", `?room=${encodeURIComponent(room)}`); } catch (e) {}
  try { localStorage.setItem("radar.room", room); } catch { }
  restoreView(room);
  if (matchMedia("(max-width:760px)").matches) {
    setSidebar(false);
  }
  openSocket();
}

// 视角记忆：刷新页面后回到上次的缩放与平移，不用重新拖。
function viewKey(room) {
  return `radar.view.${room || "default"}`;
}

function saveViewSoon() {
  // wheel / pointermove 触发很密，合并成一次写入（防抖 500ms）
  clearTimeout(saveViewSoon.timer);
  saveViewSoon.timer = setTimeout(() => {
    if (!state.map) return;
    try {
      localStorage.setItem(viewKey(state.room), JSON.stringify({
        map: state.map.id,
        zoom: state.zoom,
        panX: state.panX,
        panY: state.panY
      }));
    } catch { }
  }, 500);
}

let pendingView = null;

function restoreView(room) {
  try {
    const raw = localStorage.getItem(viewKey(room));
    if (!raw) return;
    const saved = JSON.parse(raw);
    if (!saved || !Number.isFinite(saved.zoom)) return;
    pendingView = saved;
    applyPendingView();
  } catch { }
}

function applyPendingView() {
  if (!pendingView) return;
  // 等地图就绪后再套用，否则 fit 还没算出来
  if (!state.map || !state.images.get(state.map.id)?.naturalWidth) return;
  if (pendingView.map && pendingView.map !== state.map.id) { pendingView = null; return; }
  state.zoom = Math.min(12, Math.max(.5, pendingView.zoom));
  state.panX = Number.isFinite(pendingView.panX) ? pendingView.panX : 0;
  state.panY = Number.isFinite(pendingView.panY) ? pendingView.panY : 0;
  pendingView = null;
  setText("zoom-value", `${Math.round(state.zoom * 100)}%`);
}

function drawMarker(player, point, transform) {
  const color = teamColor(player);
  const markerScale = state.markerSize / 28;  context.save();
  context.translate(point.x, point.y);
  context.scale(markerScale, markerScale);
  context.globalAlpha = player.status === 1 ? .65 : 1;
  if (player.id === state.selected) {
    context.beginPath();
    context.arc(0, 0, 20, 0, Math.PI * 2);
    context.strokeStyle = "#e3f4ee";
    context.lineWidth = 1;
    context.stroke();
  }
  context.shadowColor = "#000b";
  context.shadowBlur = 7;
  if (isCurrentView(player)) {
    context.beginPath();
    context.arc(0, 0, 21, 0, Math.PI * 2);
    context.fillStyle = "#65e5bb16";
    context.fill();
    context.rotate(projectHeading(player.dir, transform));
    context.strokeStyle = "#65e5bb99";
    context.lineWidth = 2;
    context.beginPath();
    context.moveTo(15, 0);
    context.lineTo(29, 0);
    context.stroke();
    const fill = context.createLinearGradient(-10, 0, 18, 0);
    fill.addColorStop(0, "#35b88f");
    fill.addColorStop(1, "#b9ffe4");
    context.fillStyle = fill;
    context.strokeStyle = "#091a1d";
    context.lineWidth = 3;
    context.beginPath();
    context.moveTo(18, 0);
    context.lineTo(-10, -11);
    context.lineTo(-5, 0);
    context.lineTo(-10, 11);
    context.closePath();
    context.stroke();
    context.fill();
  } else {
    context.beginPath();
    context.arc(0, 0, 14, 0, Math.PI * 2);
    context.fillStyle = "#0b151cf5";
    context.fill();
    context.strokeStyle = "#071015";
    context.lineWidth = 1;
    context.stroke();
    context.shadowBlur = 0;
    context.beginPath();
    context.arc(0, 0, 11.5, 0, Math.PI * 2);
    context.strokeStyle = color;
    context.lineWidth = 2;
    context.stroke();
    context.beginPath();
    context.arc(0, 0, 8.5, 0, Math.PI * 2);
    context.strokeStyle = "#ffffff0d";
    context.lineWidth = 1;
    context.stroke();
    context.fillStyle = "#f1f6f7";
    context.font = '600 11px Inter,"Microsoft YaHei",sans-serif';
    context.textAlign = "center";
    context.textBaseline = "middle";
    context.fillText(player.teamId >= 0 ? player.teamId : "?", 0, .5);
    if (player.status === 1) {
      context.fillStyle = "#f0a86b";
      context.strokeStyle = "#10191d";
      context.lineWidth = 2;
      context.beginPath();
      context.arc(9, 9, 3.5, 0, Math.PI * 2);
      context.fill();
      context.stroke();
    }
  }
  context.restore();
  // 高低差徽标：画在圆圈右上角，跟随图标大小缩放。
  // 基准固定为房主（发布端），不随视角切换；房主自己不显示。
  const host = hostPlayer();
  if (!player.isMe) {
    const elev = elevationLabel(player, host);
    if (elev) {
      const fontSize = Math.max(9, Math.round(10 * markerScale));
      context.save();
      context.font = `600 ${fontSize}px Inter,"Microsoft YaHei",sans-serif`;
      context.textAlign = "center";
      context.textBaseline = "middle";
      const textWidth = context.measureText(elev).width;
      const padX = 4 * markerScale;
      const boxW = textWidth + padX * 2;
      const boxH = fontSize + 6 * markerScale;
      const cx = point.x + 15 * markerScale + boxW / 2 - 2 * markerScale;
      const cy = point.y - 15 * markerScale - boxH / 2 + 2 * markerScale;
      // 底衬，保证在任何地图底色上都能看清
      context.beginPath();
      context.roundRect
        ? context.roundRect(cx - boxW / 2, cy - boxH / 2, boxW, boxH, boxH / 2)
        : context.rect(cx - boxW / 2, cy - boxH / 2, boxW, boxH);
      context.fillStyle = "#070c11d9";
      context.fill();
      context.strokeStyle = elevationColor(player, host) + "66";
      context.lineWidth = 1;
      context.stroke();
      context.fillStyle = elevationColor(player, host);
      context.fillText(elev, cx, cy + .5);
      context.restore();
    }
  }
  // 距离显示的参照点用"当前所选视角"（可能是发布端或某个队友），
  // 与高低差参照点（固定房主）是两个不同语义，必须分开声明。
  // 注意：不能把变量命名为 self —— 浏览器里 self 是 window 的全局别名，
  // 未被局部变量遮蔽时会静默取到 window 对象，导致距离恒为 0。
  const viewRef = viewPlayer();
  if ($("show-labels").checked) {
    context.font = '11px Inter,"Microsoft YaHei",sans-serif';
    context.textAlign = "center";
    context.textBaseline = "top";
    context.strokeStyle = "#070c11";
    context.lineWidth = 3;
    context.lineJoin = "round";
    const label = isCurrentView(player) ? playerName(player) : `${playerName(player)} ${Math.round(distanceMeters(player, viewRef))}m`;
    context.strokeText(label, point.x, point.y + 19 * markerScale);
    context.fillStyle = "#edf3f2";
    context.fillText(label, point.x, point.y + 19 * markerScale);
    const weapon = player.weaponName || "未上报武器";
    context.font = '10px Inter,"Microsoft YaHei",sans-serif';
    context.strokeText(weapon, point.x, point.y + 19 * markerScale + 15);
    context.fillStyle = "#b2c4c8";
    context.fillText(weapon, point.x, point.y + 19 * markerScale + 15);
  }
  state.hits.push({ id: player.id, ...point });
}

function draw(now) {
  context.clearRect(0, 0, state.width, state.height);
  state.hits = [];
  let layout = imageLayout();
  // 绘制用宽松判定：短暂断流保持最后一帧画面，不清屏、不闪
  const live = renderable(now);
  const transform = state.frame && (state.frame.mapId === state.map?.id || state.frame.mapId === "unknown")
    ? resolveTransform(state.frame, state.map) : null;
  if (layout && live && transform && state.follow) {
    const viewRef = viewPlayer();
    if (viewRef) centerPlayer(viewRef, transform);
    layout = imageLayout();
  }
  if (layout) {
    context.drawImage(layout.image, layout.x, layout.y, layout.width, layout.height);
    context.strokeStyle = "#35504855";
    context.lineWidth = 1;
    context.strokeRect(layout.x, layout.y, layout.width, layout.height);
    const metersPerPixel = 2 * state.map.extent.x / 100 / layout.width;
    const target = metersPerPixel * 95;
    const power = 10 ** Math.floor(Math.log10(target));
    const distance = [1, 2, 5, 10].map(number => number * power).find(number => number >= target) || power * 10;
    $("scale-line").style.width = `${distance / metersPerPixel}px`;
    setText("scale-label", distance >= 1000 ? `${distance / 1000} 千米` : `${distance} 米`);
  }
  if (layout && live && transform) {
    const alpha = Math.min(1, (now - state.receivedAt) / state.interpolationMs);
    // 已选择的发布端或队友始终显示，并最后绘制。
    const players = state.frame.players.filter(visible);
    const ordered = [...players.filter(player => !isCurrentView(player)), ...players.filter(isCurrentView)];
    for (const player of ordered) {
      const previous = state.previousPlayers.get(player.id);
      const position = previous && distanceMeters(previous, player) < 150 ? {
        ...player,
        x: previous.x + (player.x - previous.x) * alpha,
        y: previous.y + (player.y - previous.y) * alpha
      } : player;
      const point = pointOnCanvas(position, transform, layout);
      if (point) drawMarker(player, point, transform);
    }
  }
  if (now - state.lastUiAt > 150) { updateConnection(); state.lastUiAt = now; }
  if (now - state.lastListAt > 500) { updateList(); state.lastListAt = now; }
  requestAnimationFrame(draw);
}

canvas.addEventListener("wheel", event => {
  event.preventDefault();
  setFollow(false);
  const bounds = canvas.getBoundingClientRect();
  changeZoom(state.zoom * Math.exp(-event.deltaY * .0015), event.clientX - bounds.left, event.clientY - bounds.top);
}, { passive: false });

canvas.addEventListener("pointerdown", event => {
  if (event.button !== 0) return;
  canvas.setPointerCapture(event.pointerId);
  state.pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  state.drag = { x: event.clientX, y: event.clientY, moved: false };
  canvas.classList.add("dragging");
});

canvas.addEventListener("pointermove", event => {
  const prior = state.pointers.get(event.pointerId);
  if (!prior) return;
  const oldPoints = [...state.pointers.values()];
  state.pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  const points = [...state.pointers.values()];
  setFollow(false);
  if (points.length === 2) {
    const oldDistance = Math.hypot(oldPoints[0].x - oldPoints[1].x, oldPoints[0].y - oldPoints[1].y);
    const distance = Math.hypot(points[0].x - points[1].x, points[0].y - points[1].y);
    const bounds = canvas.getBoundingClientRect();
    if (oldDistance > 1) changeZoom(state.zoom * distance / oldDistance, (points[0].x + points[1].x) / 2 - bounds.left, (points[0].y + points[1].y) / 2 - bounds.top);
    state.drag.moved = true;
  } else if (points.length === 1) {
    state.panX += event.clientX - prior.x;
    state.panY += event.clientY - prior.y;
    if (Math.hypot(event.clientX - state.drag.x, event.clientY - state.drag.y) > 4) state.drag.moved = true;
  }
});

function endPointer(event) {
  if (!state.pointers.has(event.pointerId)) return;
  if (event.type === "pointerup" && !state.drag?.moved && state.pointers.size === 1) {
    const bounds = canvas.getBoundingClientRect();
    const hit = state.hits.find(point => Math.hypot(point.x - (event.clientX - bounds.left), point.y - (event.clientY - bounds.top)) < Math.max(17, state.markerSize * .6));
    if (hit) selectPlayer(hit.id);
  }
  state.pointers.delete(event.pointerId);
  if (!state.pointers.size) canvas.classList.remove("dragging");
}
canvas.addEventListener("pointerup", endPointer);
canvas.addEventListener("pointercancel", endPointer);
canvas.addEventListener("wheel", saveViewSoon, { passive: true });
canvas.addEventListener("pointerup", saveViewSoon);
canvas.addEventListener("dblclick", event => {
  const bounds = canvas.getBoundingClientRect();
  changeZoom(state.zoom * 1.5, event.clientX - bounds.left, event.clientY - bounds.top);
});

$("logout-button").addEventListener("click", async () => {
  try {
    disconnect();
    toast("已退出房间");
  } catch { toast("退出失败，请重试"); }
});
for (const name of ["show-teammates", "show-enemies", "show-labels"]) $(name).addEventListener("change", updateList);
$("marker-size").addEventListener("input", event => {
  state.markerSize = Number(event.target.value);
  setText("marker-size-value", `${state.markerSize} px`);
  try { localStorage.setItem("radar.marker-size", String(state.markerSize)); } catch { }
});
try {
  const savedSize = Number(localStorage.getItem("radar.marker-size"));
  if (savedSize >= 5 && savedSize <= 44) {
    state.markerSize = savedSize;
    $("marker-size").value = savedSize;
    setText("marker-size-value", `${savedSize} px`);
  }
} catch { }
$("zoom-in").addEventListener("click", () => changeZoom(state.zoom * 1.3));
$("zoom-out").addEventListener("click", () => changeZoom(state.zoom / 1.3));
$("fit-map").addEventListener("click", () => { state.zoom = 1; state.panX = state.panY = 0; setFollow(false); });
$("locate-self").addEventListener("click", () => {
  if (!renderable()) { toast("尚未收到视角位置"); return; }
  setFollow(!state.follow);
});
$("fullscreen").addEventListener("click", async () => {
  try {
    if (document.fullscreenElement) await document.exitFullscreen();
    else await stage.requestFullscreen();
  } catch { toast("当前浏览器暂不支持全屏"); }
});
$("close-selection").addEventListener("click", () => { state.selected = ""; $("selection").hidden = true; });
function setSidebar(open) {
  $("sidebar").classList.toggle("closed", !open);
  $("workspace").classList.toggle("sidebar-collapsed", !open);
  $("sidebar").inert = !open;
  $("menu-toggle").setAttribute("aria-expanded", String(open));
  $("menu-toggle").setAttribute("aria-label", open ? "收起侧边栏" : "展开侧边栏");
}
$("menu-toggle").addEventListener("click", () => setSidebar($("sidebar").classList.contains("closed")));
$("share-button").addEventListener("click", async () => {
  const invitation = `radar://localhost/radar?room=${encodeURIComponent(state.room)}`;
  try { await navigator.clipboard.writeText(invitation); toast("房间链接已复制"); }
  catch { window.prompt("复制房间链接", invitation); }
});
new ResizeObserver(resize).observe(stage);
window.addEventListener("beforeunload", disconnect);

// 内置离线页：点状态栏可重新探测数据源，127.0.0.1:4399 上线后即可接入实时数据
window.__radarReconnect = () => {
  clearTimeout(state.reconnectTimer);
  try { state.socket?.close(); } catch { }
  state.socket = null;
  state.closed = false;
  state.reconnectAttempt = 0;
  openSocket();
  toast("正在重新连接数据源");
};
$("connection-state").addEventListener("click", () => { if (state.localMode) window.__radarReconnect(); });

(function bootLocalRadar() {
  try {
    state.csrfToken = "local";
    state.localMode = true;
    state.maps = [{"id":"Dam_Iris","name":"零号大坝","image":"maps/lhdb.jpg","center":{"x":358155.688,"y":-750191.75},"extent":{"x":81086.305,"y":80988.5},"rotationType":0},{"id":"Forrest","name":"长弓溪谷","image":"maps/cgxg.jpg","center":{"x":330551.75,"y":-639913.875},"extent":{"x":112800,"y":112800},"rotationType":1},{"id":"Brakkesh","name":"巴克什","image":"maps/bks.jpg","center":{"x":380000,"y":-456000},"extent":{"x":60000,"y":60000},"rotationType":0},{"id":"Spacecenter","name":"航天基地","image":"maps/htjd.jpg","center":{"x":669337,"y":-446449.75},"extent":{"x":65442.871,"y":65442.871},"rotationType":0},{"id":"Tide","name":"潮汐监狱","image":"maps/cxjy.jpg","center":{"x":50383.465,"y":-51155.902},"extent":{"x":36596.422,"y":36596.422},"rotationType":0},{"id":"AZ-5","name":"AZ3 核电站","image":"maps/az3.jpg","center":{"x":197518.906,"y":-204814.047},"extent":{"x":80999.18,"y":80831.398},"rotationType":2}];
    setMap();
    connect("646169");
    requestAnimationFrame(draw);
  } catch (e) {
    toast("初始化失败：" + (e && e.message ? e.message : e));
  }
})();
