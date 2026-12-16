/* 收音机 App 前端 */
(() => {
  'use strict';

  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];

  const state = {
    stations: [],
    byId: new Map(),
    view: { type: 'all', cat: null },
    sort: 'default',
    q: '',
    favs: new Set(),
    recent: [],
    volume: 0.8,
    lastId: null,
    playing: null,
    sleepMin: 0,
    sleepAt: 0,
    custom: [],   // 用户自己加的电台
    hidden: [],   // 被删掉的内置电台 id
  };

  const audio = new Audio();
  audio.preload = 'none';
  audio.volume = 0.8;

  let hls = null;
  let actx = null, analyser = null, srcNode = null, vizData = null, vizRAF = 0;

  /* ---------------- 工具 ---------------- */
  const norm = (s) => (s || '').toLowerCase().replace(/\s+/g, '');
  const MOBILE = window.matchMedia('(max-width: 720px)');

  let toastTimer = 0;
  function toast(msg, warn = false) {
    const el = $('#toast');
    el.textContent = msg;
    el.classList.toggle('warn', warn);
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove('show'), 2600);
  }

  const PALETTE = [
    ['#ffb454', '#ff7d3b'], ['#7aa2ff', '#4b6cf5'], ['#5fd0a8', '#2f9e78'],
    ['#ff8fab', '#e0517a'], ['#b58bff', '#7c4dff'], ['#ffd166', '#f0932b'],
    ['#66d9e8', '#22a6b3'], ['#f78fb3', '#c44569'],
  ];
  function placeholder(name) {
    let h = 0;
    for (const ch of name) h = (h * 31 + ch.codePointAt(0)) >>> 0;
    const [a, b] = PALETTE[h % PALETTE.length];
    const ch = [...name.trim()][0] || 'FM';
    return { bg: `linear-gradient(145deg, ${a}, ${b})`, ch };
  }

  /* ---------------- 数据 ---------------- */
  let baseStations = []; // 接口返回的原始电台，删除/恢复都以它为基准重算

  // 全量列表 = 自定义台（排前面） + 内置台（去掉隐藏的）
  function rebuildStations() {
    const hidden = new Set(state.hidden);
    state.stations = state.custom.concat(baseStations.filter((s) => !hidden.has(s.id)));
    state.byId = new Map(state.stations.map((s) => [s.id, s]));
  }

  async function boot() {
    const [sts, st] = await Promise.all([
      fetch('/api/stations').then((r) => r.json()),
      fetch('/api/state').then((r) => r.json()).catch(() => ({})),
    ]);
    baseStations = sts;
    state.favs = new Set(st.favorites || []);
    state.recent = st.history || [];
    state.volume = typeof st.volume === 'number' ? st.volume : 0.8;
    state.lastId = st.lastId || null;
    state.custom = Array.isArray(st.custom) ? st.custom : [];
    state.hidden = Array.isArray(st.hidden) ? st.hidden : [];
    rebuildStations();

    audio.volume = state.volume;
    $('#vol').value = Math.round(state.volume * 100);
    $('#npVol').value = Math.round(state.volume * 100);

    buildCats();
    updateCounts();
    updateRestoreBtn();
    updateBrand();
    setView(defaultView());

    if (state.lastId && state.byId.has(state.lastId)) {
      const s = state.byId.get(state.lastId);
      showNow(s, false);
    }

    // 桌面小部件：上报当前状态，并开始接收小部件指令
    reportNow(true);
    pumpCommands();
    setInterval(() => reportNow(true), 6000);
  }

  // 默认打开哪一栏：有播放记录就先看「最近播放」，什么都没有才落到全部
  function defaultView() {
    if (state.recent.length) return { type: 'recent' };
    return { type: 'all' };
  }

  function saveState() {
    clearTimeout(saveState.t);
    saveState.t = setTimeout(() => {
      fetch('/api/state', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          favorites: [...state.favs],
          history: state.recent,
          volume: state.volume,
          lastId: state.lastId,
          custom: state.custom,
          hidden: state.hidden,
        }),
      }).catch(() => {});
    }, 350);
  }

  /* ---------------- 桌面小部件联动 ---------------- */
  let nowSentAt = 0;
  function reportNow(force) {
    const t = Date.now();
    if (!force && t - nowSentAt < 250) return;
    nowSentAt = t;
    fetch('/api/now', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        id: state.playing || state.lastId || '',
        playing: !!state.playing && !audio.paused,
        paused: !!state.playing && audio.paused,
      }),
    }).catch(() => {});
  }

  let cmdSince = null;
  async function pumpCommands() {
    for (;;) {
      try {
        const r = await fetch(`/api/cmd?since=${cmdSince === null ? '' : cmdSince}&wait=20`);
        const d = await r.json();
        cmdSince = d.seq;
        (d.cmds || []).forEach(handleCmd);
      } catch (_) {
        await new Promise((r) => setTimeout(r, 1500));
      }
    }
  }

  function handleCmd(c) {
    try {
      if (c.cmd === 'toggle') {
        if (!state.playing) {
          const id = state.lastId && state.byId.has(state.lastId)
            ? state.lastId
            : (listCache[0] || state.stations[0] || {}).id;
          if (id) play(id);
        } else {
          audio.paused ? resume() : pause();
        }
      } else if (c.cmd === 'next') {
        step(1);
      } else if (c.cmd === 'prev') {
        step(-1);
      } else if (c.cmd === 'play' && c.id && state.byId.has(c.id)) {
        play(c.id);
      } else if (c.cmd === 'stop') {
        if (state.playing) pause();
      } else if (c.cmd === 'fav') {
        const id = state.playing || state.lastId;
        if (id) toggleFav(id);
      } else if (c.cmd === 'show') {
        try { window.focus(); } catch (_) {}
      }
    } catch (e) {
      console.error(e);
    }
    reportNow(true);
  }

  /* ---------------- 侧栏 ---------------- */
  let catList = [];

  function buildCats() {
    const counts = new Map();
    for (const s of state.stations) {
      for (const c of s.cats || []) counts.set(c, (counts.get(c) || 0) + 1);
    }
    const order = ['资讯', '音乐', '交通', '综合', '经济', '文艺', '都市', '生活', '网络', '旅游', '方言', '曲艺', '体育', '双语'];
    const list = [...counts.entries()].sort((a, b) => {
      const ia = order.indexOf(a[0]), ib = order.indexOf(b[0]);
      return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib) || b[1] - a[1];
    });
    catList = list;
    const CAT_COLORS = ['#ffb454', '#7aa2ff', '#5fd0a8', '#ff8fab', '#b58bff', '#ffd166', '#66d9e8', '#f0932b'];
    $('#navCats').innerHTML = list
      .map(([c, n], i) => `<button class="nav-item" data-view="cat" data-cat="${c}">
        <i class="dot" style="background:${CAT_COLORS[i % CAT_COLORS.length]}"></i>
        <span>${c}</span><em>${n}</em></button>`)
      .join('');

    // 手机端顶部横条：最近播放 / 收藏 / 全部 + 各分类
    const chips = [
      ['recent', '', '最近播放', state.recent.length],
      ['fav', '', '我的收藏', state.favs.size],
      ['all', '', '全部', state.stations.length],
    ].concat(list.map(([c, n]) => ['cat', c, c, n]));
    $('#chips').innerHTML = chips
      .map(([view, cat, label, n], i) =>
        `<button class="chip${view === defaultView().type && !cat ? ' active' : ''}" data-view="${view}"${cat ? ` data-cat="${cat}"` : ''}>` +
        `<span>${label}</span><em>${n}</em></button>`)
      .join('') +
      `<button class="chip chip-add" data-view="add"><span>＋ 添加电台</span></button>`;
  }

  function updateBrand() {
    $('#brandSub').textContent = `${state.stations.length.toLocaleString()} 个电台 · 直播`;
  }

  // 隐藏台恢复按钮：有隐藏项才显示
  function updateRestoreBtn() {
    const n = state.hidden.length;
    $('#restoreBtn').hidden = n === 0;
    $('#hiddenCount').textContent = n;
  }

  /* ---------------- 手机抽屉 ---------------- */
  let drawerPushed = false;

  function setDrawer(open) {
    const wasOpen = $('.sidebar').classList.contains('open');
    $('.sidebar').classList.toggle('open', open);
    $('#scrim').classList.toggle('show', open);
    // 借一层历史记录，让安卓返回键先收起抽屉而不是退出应用
    if (open && !wasOpen && !drawerPushed) {
      drawerPushed = true;
      try { history.pushState({ drawer: 1 }, ''); } catch (e) { /* file:// 下可能失败 */ }
    } else if (!open && wasOpen && drawerPushed) {
      drawerPushed = false;
      try { history.back(); } catch (e) {}
    }
  }

  window.addEventListener('popstate', () => {
    // 返回键：先收播放页，再收抽屉
    if (npPushed) { npPushed = false; setNowPage(false, false); return; }
    if (!drawerPushed) return;
    drawerPushed = false;
    $('.sidebar').classList.remove('open');
    $('#scrim').classList.remove('show');
  });

  /* ---------------- 全屏正在播放页 ---------------- */
  let npPushed = false;

  function setNowPage(open, useHistory = true) {
    const el = $('#nowPage');
    const isOpen = el.classList.contains('open');
    if (open === isOpen) return;
    el.classList.toggle('open', open);
    el.setAttribute('aria-hidden', open ? 'false' : 'true');
    document.body.classList.toggle('np-open', open);
    if (open) {
      if (!npPushed && useHistory) {
        npPushed = true;
        try { history.pushState({ np: 1 }, ''); } catch (e) { /* file:// 下可能失败 */ }
      }
    } else if (npPushed) {
      npPushed = false;
      if (useHistory) { try { history.back(); } catch (e) {} }
    }
  }

  function openNow() {
    if ($('.sidebar').classList.contains('open')) setDrawer(false);
    setNowPage(true);
  }

  function updateCounts() {
    $('#cAll').textContent = state.stations.length.toLocaleString();
    $('#cFav').textContent = state.favs.size;
    $('#cRecent').textContent = state.recent.length;
    const map = { recent: state.recent.length, fav: state.favs.size, all: state.stations.length };
    $$('#chips .chip').forEach((b) => {
      const n = map[b.dataset.view];
      if (n === undefined) return;
      const em = b.querySelector('em');
      if (em) em.textContent = n;
    });
  }

  /* ---------------- 过滤 ---------------- */
  function currentList() {
    const v = state.view;
    const q = norm(state.q);
    let list = state.stations;

    // 有关键词就搜全站，免得人在「最近播放」里搜半天以为没这个台
    if (q) {
      list = list.filter(
        (s) => norm(s.name).includes(q) || (s.cats || []).some((c) => norm(c).includes(q)) || norm(s.desc).includes(q)
      );
    } else if (v.type === 'fav') {
      list = list.filter((s) => state.favs.has(s.id));
    } else if (v.type === 'recent') {
      list = state.recent.map((id) => state.byId.get(id)).filter(Boolean);
    } else if (v.type === 'cat') {
      list = list.filter((s) => (s.cats || []).includes(v.cat));
    }

    if (state.sort === 'name') {
      list = [...list].sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans-CN'));
    }
    return list;
  }

  function viewTitle() {
    if (state.q) return `搜索「${state.q}」`;
    const v = state.view;
    if (v.type === 'fav') return '我的收藏';
    if (v.type === 'recent') return '最近播放';
    if (v.type === 'cat') return v.cat;
    return '全部电台';
  }

  /* ---------------- 渲染 ---------------- */
  // 一屏能放十几行，一次只铺 60 个，滚到底再续，2000 多个台也不卡
  const PAGE = 60;
  let rendered = 0, listCache = [], cardEls = new Map();

  function render() {
    listCache = currentList();
    rendered = 0;
    cardEls.clear();
    const grid = $('#grid');
    grid.innerHTML = '';
    $('#viewTitle').textContent = viewTitle();
    $('#viewCount').textContent = `${listCache.length.toLocaleString()} 个`;

    const empty = listCache.length === 0;
    $('#empty').hidden = !empty;
    if (empty) {
      $('#emptyText').textContent =
        state.view.type === 'fav' ? '还没有收藏的电台，点列表右边的心形收藏'
          : state.view.type === 'recent' ? '还没有播放记录，听过的电台会自动排在这里'
            : '没有找到匹配的电台';
      return;
    }
    appendPage();
  }

  function appendPage() {
    const grid = $('#grid');
    const end = Math.min(rendered + PAGE, listCache.length);
    if (end <= rendered) return;
    const from = rendered;
    let html = '';
    for (let i = from; i < end; i += 1) html += cardHTML(listCache[i], i);
    grid.insertAdjacentHTML('beforeend', html);
    const kids = grid.children;
    for (let i = from; i < end; i += 1) cardEls.set(kids[i].dataset.id, kids[i]);
    rendered = end;
  }

  function cardHTML(s, idx) {
    const playing = state.playing === s.id;
    const ph = placeholder(s.name);
    // 手机上 18px 台标放不下播放浮层、音柱，干脆不生成这些节点：
    // 每行少一半 DOM，两千多行也不至于卡
    const lite = MOBILE.matches;
    const cover = s.cover
      ? `<img src="${s.cover}" alt="" loading="lazy" decoding="async" onerror="this.remove()">`
      : `<div class="ph" style="background:${ph.bg}">${ph.ch}</div>`;
    return `
      <div class="card${playing ? ' playing' : ''}" data-id="${s.id}" style="animation-delay:${Math.min(idx, 24) * 12}ms">
        <div class="card-cover">
          ${cover}
          ${lite ? '' : '<div class="card-play"><i><svg viewBox="0 0 24 24" fill="currentColor"><path d="M8 5.5v13l11-6.5z"/></svg></i></div>'}
          ${!lite && playing ? '<div class="eq"><span></span><span></span><span></span><span></span></div>' : ''}
        </div>
        <button class="card-fav ${state.favs.has(s.id) ? 'on' : ''}" title="收藏">
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9"><path d="M12 20s-7.5-4.7-7.5-9.4A4.1 4.1 0 0 1 12 7.6a4.1 4.1 0 0 1 7.5 3c0 4.7-7.5 9.4-7.5 9.4Z"/></svg>
        </button>
        <div class="card-name" title="${s.name}">${s.name}</div>
        <div class="card-cat">${(s.cats || []).join(' · ')}${s.src === 'rb' ? ' · 网络' : ''}</div>
      </div>`;
  }

  /* 滚动增量渲染：空闲时再补下一页，免得跟滚动抢帧 */
  let pendingIdle = 0;
  function schedulePage() {
    if (pendingIdle) return;
    const run = () => { pendingIdle = 0; appendPage(); };
    if (window.requestIdleCallback) pendingIdle = requestIdleCallback(run, { timeout: 220 });
    else pendingIdle = setTimeout(run, 60);
  }

  function initScroll() {
    const content = $('.content');
    content.addEventListener('scroll', () => {
      if (rendered >= listCache.length) return;
      if (content.scrollTop + content.clientHeight > content.scrollHeight - 1200) schedulePage();
    }, { passive: true });
  }

  // 只在切歌时更新前后两张卡，别去遍历几千个节点
  function refreshOne(id) {
    const el = cardEls.get(id);
    if (!el) return;
    const playing = id === state.playing;
    el.classList.toggle('playing', playing);
    const fav = el.querySelector('.card-fav');
    if (fav) fav.classList.toggle('on', state.favs.has(id));
    if (MOBILE.matches) return; // 手机上没有音柱
    const cover = el.querySelector('.card-cover');
    if (!cover) return;
    const has = !!cover.querySelector('.eq');
    if (playing && !has) {
      cover.insertAdjacentHTML('beforeend', '<div class="eq"><span></span><span></span><span></span><span></span></div>');
    } else if (!playing && has) {
      cover.querySelector('.eq').remove();
    }
  }

  function refreshCards(prevId) {
    if (prevId) refreshOne(prevId);
    if (state.playing) refreshOne(state.playing);
  }

  /* ---------------- 收藏 ---------------- */
  function toggleFav(id) {
    if (!id) return;
    if (state.favs.has(id)) {
      state.favs.delete(id);
      toast('已取消收藏');
    } else {
      state.favs.add(id);
      toast('已加入收藏，在「我的收藏」里能找到');
    }
    updateCounts();
    refreshOne(id);
    $('#favBtn').classList.toggle('on', state.favs.has(state.playing));
    $('#npFav').classList.toggle('on', state.favs.has(id));
    if (state.view.type === 'fav') render();
    saveState();
    reportNow(true);
  }

  /* ---------------- 自定义电台 / 删除 ---------------- */
  function stopPlayback() {
    clearTimeout(watchdog);
    destroyHls();
    suspended = true;
    srcGen++;
    curSources = []; curIdx = 0; curStation = null;
    audio.pause();
    audio.removeAttribute('src');
    try { audio.load(); } catch (_) {}
    state.playing = null;
    state.lastId = null;
    setLoading(false);
    setPlayingIcon(false);
    $('#nowName').textContent = '未播放';
    $('#nowMeta').textContent = '点这里展开播放页';
    $('#favBtn').classList.remove('on');
    if ('mediaSession' in navigator) { try { navigator.mediaSession.metadata = null; } catch (_) {} }
    setNowPage(false);
  }

  function deleteStation(id) {
    const s = state.byId.get(id);
    if (!s) return;
    if (s.src === 'user') {
      state.custom = state.custom.filter((x) => x.id !== id);
    } else if (!state.hidden.includes(id)) {
      state.hidden.push(id);
    }
    state.favs.delete(id);
    state.recent = state.recent.filter((x) => x !== id);
    if (state.playing === id) stopPlayback();
    rebuildStations();
    buildCats();
    // 分类被删空了就回全部（catList 要在 buildCats 之后才是最新的）
    if (state.view.type === 'cat' && !catList.some(([c]) => c === state.view.cat)) {
      state.view = { type: 'all' };
    }
    updateCounts();
    updateRestoreBtn();
    updateBrand();
    markActive();
    render();
    saveState();
    toast(`已删除「${s.name}」`);
  }

  // 只删最近播放记录，电台本身留着
  function removeRecent(id) {
    const s = state.byId.get(id);
    state.recent = state.recent.filter((x) => x !== id);
    updateCounts();
    if (state.view.type === 'recent') render();
    saveState();
    toast(`已从最近播放移除${s ? '「' + s.name + '」' : ''}`);
  }

  function restoreHidden() {
    const n = state.hidden.length;
    if (!n) return;
    state.hidden = [];
    rebuildStations();
    buildCats();
    updateCounts();
    updateRestoreBtn();
    updateBrand();
    markActive();
    render();
    saveState();
    toast(`已恢复 ${n} 个电台`);
  }

  function addCustom(name, url) {
    const isHls = /\.m3u8(\?|#|$)/i.test(url);
    const id = 'u' + Date.now().toString(36) + Math.random().toString(36).slice(2, 5);
    state.custom.unshift({
      id,
      name,
      cats: ['自定义'],
      cover: '',
      desc: '自定义电台',
      src: 'user',
      hls: '',
      ups: [],
      off: [{ u: url, kind: isHls ? 'hls' : 'audio' }],
    });
    rebuildStations();
    buildCats();
    updateCounts();
    updateBrand();
    setView({ type: 'cat', cat: '自定义' });
    play(id);
    saveState();
  }

  /* ---------------- 动作表（长按）/ 添加弹窗 ---------------- */
  let sheetId = null;

  function openSheet(id) {
    const s = state.byId.get(id);
    if (!s) return;
    sheetId = id;
    $('#sheetName').textContent = s.name;
    // 「最近播放」视图里除了删台，还多一条只删记录的选项
    $('#actRecent').hidden = !(state.view.type === 'recent' && !state.q);
    $('#actDelete').textContent = s.src === 'user' ? '删除自定义电台' : '删除电台';
    $('#sheet').hidden = false;
  }

  function closeSheet() {
    $('#sheet').hidden = true;
    sheetId = null;
  }

  function openAddModal() {
    $('#addName').value = '';
    $('#addUrl').value = '';
    $('#addModal').hidden = false;
    setTimeout(() => $('#addName').focus(), 60);
  }

  function closeAddModal() {
    $('#addModal').hidden = true;
  }

  function submitAdd() {
    const name = $('#addName').value.trim();
    const url = $('#addUrl').value.trim();
    if (!name) { toast('请填写电台名称', true); $('#addName').focus(); return; }
    if (!/^https?:\/\//i.test(url)) { toast('流地址需以 http:// 或 https:// 开头', true); $('#addUrl').focus(); return; }
    if (state.custom.some((s) => s.off && s.off[0] && s.off[0].u === url)) {
      toast('这个流地址已经添加过了', true);
      return;
    }
    closeAddModal();
    addCustom(name, url);
    toast(`已添加「${name}」，正在尝试播放…`);
  }

  /* ---------------- 播放 ---------------- */
  function destroyHls() {
    if (hls) { try { hls.destroy(); } catch (_) {} hls = null; }
  }

  function ensureAudioGraph() {
    if (actx) return;
    try {
      actx = new (window.AudioContext || window.webkitAudioContext)();
      srcNode = actx.createMediaElementSource(audio);
      analyser = actx.createAnalyser();
      analyser.fftSize = 128;
      analyser.smoothingTimeConstant = 0.78;
      srcNode.connect(analyser);
      analyser.connect(actx.destination);
      vizData = new Uint8Array(analyser.frequencyBinCount);
      drawViz();
    } catch (_) { actx = null; }
  }

  let curSources = [], curIdx = 0, watchdog = 0, curStation = null;
  let srcGen = 0, suspended = false; // srcGen 使过期的加载回调失效；suspended 表示用户暂停中、连接已释放

  function buildSources(s) {
    const list = [];
    const sid = encodeURIComponent(s.id);
    const offs = Array.isArray(s.off) ? s.off : [];
    // 顺序：蜻蜓 HLS → 蜻蜓 mp3 → 官方直连源（仅作兜底，蜻蜓挂了才用）
    if (s.hls) list.push({ kind: 'hls', url: `/hls?id=${sid}` });
    if (s.ups && s.ups.length) list.push({ kind: 'mp3', url: `/stream?id=${sid}` });
    offs.filter(o => o.kind === 'hls')
        .forEach(o => list.push({ kind: 'hls', url: `/hls?id=${sid}&u=${encodeURIComponent(o.u)}` }));
    offs.filter(o => o.kind === 'audio')
        .forEach(o => list.push({ kind: 'mp3', url: `/stream?id=${sid}&u=${encodeURIComponent(o.u)}` }));
    if (!list.length) list.push({ kind: 'mp3', url: `/stream?id=${sid}` });
    return list;
  }

  function play(id) {
    const s = state.byId.get(id);
    if (!s) return;
    if (state.playing === id && !audio.paused) { pause(); return; }

    const prevId = state.playing;
    curStation = s;
    state.playing = id;
    state.lastId = id;
    showNow(s, true);
    refreshCards(prevId);
    setPlayingIcon(false);
    curSources = buildSources(s);
    curIdx = 0;
    startSource();
  }

  function startSource() {
    clearTimeout(watchdog);
    destroyHls();
    const src = curSources[curIdx];
    if (!src) return;
    suspended = false;
    const gen = ++srcGen;
    setLoading(true);
    setPlayingIcon(false);

    const ok = () => {
      if (gen !== srcGen || suspended) return;
      clearTimeout(watchdog);
      setLoading(false);
      audio.play().then(() => {
        if (gen !== srcGen || suspended) return;
        setPlayingIcon(true);
        state.recent = [state.playing, ...state.recent.filter((x) => x !== state.playing)].slice(0, 40);
        updateCounts();
        saveState();
        setMediaSession(curStation);
        if (actx && actx.state === 'suspended') actx.resume();
      }).catch(() => {
        if (gen !== srcGen || suspended) return;
        setLoading(false);
        setPlayingIcon(false);
        toast('播放被拦截，请再点一次', true);
      });
    };

    if (src.kind === 'hls') {
      if (window.Hls && Hls.isSupported()) {
        hls = new Hls({ enableWorker: true, backBufferLength: 30 });
        hls.loadSource(src.url);
        hls.attachMedia(audio);
        hls.on(Hls.Events.MANIFEST_PARSED, ok);
        hls.on(Hls.Events.ERROR, (_e, d) => {
          if (d.fatal && gen === srcGen && !suspended) nextSource();
        });
      } else {
        audio.src = src.url;
        audio.load();
        audio.addEventListener('loadedmetadata', () => { if (gen === srcGen) ok(); }, { once: true });
      }
    } else {
      audio.src = `${src.url}&t=${Date.now()}`;
      audio.load();
      audio.addEventListener('loadedmetadata', () => { if (gen === srcGen) ok(); }, { once: true });
    }

    ensureAudioGraph();
    if (actx && actx.state === 'suspended') actx.resume();

    // 看门狗：9 秒还没拿到元数据就换下一个源
    watchdog = setTimeout(() => {
      if (gen !== srcGen || suspended) return;
      if (audio.readyState < 2) nextSource();
    }, 9000);
  }

  function nextSource() {
    clearTimeout(watchdog);
    destroyHls();
    if (suspended) return;
    if (curIdx + 1 < curSources.length) {
      curIdx++;
      toast('当前源无响应，正在切换备用源…');
      startSource();
    } else {
      setLoading(false);
      setPlayingIcon(false);
      toast(`「${curStation ? curStation.name : ''}」暂时无法播放`, true);
    }
  }

  // 暂停：释放流连接。直播流停久了连接/缓冲都会失效，继续播放时统一重新连接音源
  function pause() {
    suspended = true;
    srcGen++;
    clearTimeout(watchdog);
    audio.pause();
    destroyHls();
    audio.removeAttribute('src');
    try { audio.load(); } catch (_) {}
    setLoading(false);
    setPlayingIcon(false);
    setMediaSessionPlayback('paused');
    reportNow(true);
  }

  // 继续播放：不再续用暂停前的连接，直接从当前音源重新连接
  function resume() {
    if (!state.playing) return;
    suspended = false;
    if (!curStation || !curSources.length) {
      if (state.byId.has(state.playing)) play(state.playing);
      return;
    }
    startSource();
  }

  function togglePlay() {
    if (!state.playing) {
      const list = listCache.length ? listCache : state.stations;
      if (list.length) play(list[0].id);
      return;
    }
    audio.paused ? resume() : pause();
  }

  function step(dir) {
    const list = listCache.length ? listCache : state.stations;
    if (!list.length) return;
    const i = list.findIndex((s) => s.id === state.playing);
    const next = list[(i + dir + list.length) % list.length];
    if (next) play(next.id);
  }

  function setLoading(on) {
    $('#spinner').classList.toggle('is-hidden', !on);
    $('#playBtn').classList.toggle('loading', on);
    $('#npSpinner').classList.toggle('is-hidden', !on);
    $('#npPlay').classList.toggle('loading', on);
  }

  function setPlayingIcon(playing) {
    $('#icoPlay').classList.toggle('is-hidden', playing);
    $('#icoPause').classList.toggle('is-hidden', !playing);
    $('#npIcoPlay').classList.toggle('is-hidden', playing);
    $('#npIcoPause').classList.toggle('is-hidden', !playing);
    $('#nowPage').classList.toggle('is-playing', playing);
    if (!playing) setMediaSessionPlayback('paused');
    else setMediaSessionPlayback('playing');
    notifyNative(curStation ? curStation.name : '', playing);
    reportNow();
  }

  // 桌面版没有这个桥，安卓壳里才有；用来更新通知栏
  function notifyNative(name, playing) {
    try {
      if (window.AndroidRadio) window.AndroidRadio.nowPlaying(name || '', !!playing);
    } catch (_) {}
  }

  function coverHTML(s) {
    if (s.cover) return `<img src="${s.cover}" alt="">`;
    const ph = placeholder(s.name);
    return `<div class="ph" style="background:${ph.bg}">${ph.ch}</div>`;
  }

  function showNow(s, active) {
    $('#nowCover').innerHTML = coverHTML(s);
    $('#nowName').textContent = s.name;
    $('#nowMeta').textContent = active
      ? `${(s.cats || []).join(' · ')} · 直播中`
      : `${(s.cats || []).join(' · ')} · 上次收听`;
    $('#favBtn').classList.toggle('on', state.favs.has(s.id));

    // 全屏播放页
    $('#npCover').innerHTML = coverHTML(s);
    $('#npName').textContent = s.name;
    const kindLabel = s.src === 'user' ? '' : s.src === 'rb' ? ' · 网络电台' : ' · FM 直播';
    $('#npMeta').textContent = `${(s.cats || []).join(' · ')}${kindLabel}`;
    $('#npFav').classList.toggle('on', state.favs.has(s.id));
    const bg = $('#npBg');
    bg.style.backgroundImage = s.cover
      ? `url("${s.cover}")`
      : placeholder(s.name).bg;
    reportNow();
  }

  /* ---------------- 频谱 ---------------- */
  const viz = $('#viz');
  const vctx = viz.getContext('2d');

  function resizeViz() {
    const dpr = window.devicePixelRatio || 1;
    viz.width = Math.floor(viz.clientWidth * dpr);
    viz.height = Math.floor(viz.clientHeight * dpr);
    vctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }

  function drawViz() {
    cancelAnimationFrame(vizRAF);
    const draw = () => {
      vizRAF = requestAnimationFrame(draw);
      const w = viz.clientWidth, h = viz.clientHeight;
      vctx.clearRect(0, 0, w, h);

      if (!analyser) return;
      analyser.getByteFrequencyData(vizData);
      const n = 64;
      const bw = w / n;
      const grad = vctx.createLinearGradient(0, 0, w, 0);
      grad.addColorStop(0, 'rgba(255,180,84,.95)');
      grad.addColorStop(.55, 'rgba(255,140,60,.85)');
      grad.addColorStop(1, 'rgba(255,120,90,.55)');
      vctx.fillStyle = grad;
      for (let i = 0; i < n; i++) {
        const v = vizData[i] / 255;
        const bh = Math.max(1, v * h);
        vctx.fillRect(i * bw, h - bh, Math.max(1, bw - 1.2), bh);
      }
    };
    draw();
  }

  /* ---------------- 音量 ---------------- */
  function setVolume(v) {
    state.volume = Math.max(0, Math.min(1, v));
    audio.volume = state.volume;
    audio.muted = state.volume === 0;
    $('#vol').value = Math.round(state.volume * 100);
    $('#npVol').value = Math.round(state.volume * 100);
    $('#muteBtn').classList.toggle('on', state.volume === 0);
    $('#npMute').classList.toggle('on', state.volume === 0);
    saveState();
  }

  /* ---------------- 睡眠定时 ---------------- */
  let sleepTimer = 0;
  function setSleep(min) {
    state.sleepMin = min;
    clearTimeout(sleepTimer);
    $$('#sleepPop .sleep-opts button').forEach((b) => b.classList.toggle('active', +b.dataset.min === min));
    if (!min) {
      $('#sleepLabel').textContent = '';
      $('#sleepBtn').classList.remove('on');
      toast('已关闭睡眠定时');
      return;
    }
    $('#sleepBtn').classList.add('on');
    const tick = () => {
      state.sleepAt = Date.now() + min * 60000;
      const end = state.sleepAt;
      const upd = () => {
        const left = end - Date.now();
        if (left <= 0) { pause(); toast('睡眠定时结束，已停止播放'); setSleep(0); return; }
        const m = Math.floor(left / 60000), s = Math.floor((left % 60000) / 1000);
        $('#sleepLabel').textContent = `${m}:${String(s).padStart(2, '0')}`;
        sleepTimer = setTimeout(upd, 1000);
      };
      upd();
    };
    tick();
    toast(`${min} 分钟后停止播放`);
  }

  /* ---------------- 系统媒体控制 ---------------- */
  function setMediaSession(s) {
    if (!('mediaSession' in navigator)) return;
    navigator.mediaSession.metadata = new MediaMetadata({
      title: s.name,
      artist: (s.cats || []).join(' · ') || '收音机',
      album: '收音机 · 直播',
      artwork: s.cover ? [{ src: s.cover, sizes: '512x512', type: 'image/jpeg' }] : [],
    });
    navigator.mediaSession.setActionHandler('play', resume);
    navigator.mediaSession.setActionHandler('pause', pause);
    navigator.mediaSession.setActionHandler('previoustrack', () => step(-1));
    navigator.mediaSession.setActionHandler('nexttrack', () => step(1));
    navigator.mediaSession.setActionHandler('stop', pause);
  }

  function setMediaSessionPlayback(st) {
    if ('mediaSession' in navigator) navigator.mediaSession.playbackState = st;
  }

  /* ---------------- 事件绑定 ---------------- */
  function bind() {
    $('#navMain').addEventListener('click', (e) => {
      const b = e.target.closest('.nav-item');
      if (!b) return;
      setView({ type: b.dataset.view });
      setDrawer(false);
    });
    $('#navCats').addEventListener('click', (e) => {
      const b = e.target.closest('.nav-item');
      if (!b) return;
      setView({ type: 'cat', cat: b.dataset.cat });
      setDrawer(false);
    });
    $('#chips').addEventListener('click', (e) => {
      const b = e.target.closest('.chip');
      if (!b) return;
      if (b.dataset.view === 'add') { openAddModal(); return; }
      setView(b.dataset.cat ? { type: 'cat', cat: b.dataset.cat } : { type: b.dataset.view });
    });
    $('#addBtn').addEventListener('click', () => { setDrawer(false); openAddModal(); });
    $('#restoreBtn').addEventListener('click', restoreHidden);

    // 长按卡片（移动端按住 / 桌面按住或右键）弹出操作表
    let pressTimer = 0, pressStart = null, pressClickGuard = 0;

    function cancelPress() {
      clearTimeout(pressTimer);
      pressTimer = 0;
      pressStart = null;
    }

    function startPress(card, x, y) {
      cancelPress();
      pressStart = { x, y };
      pressTimer = setTimeout(() => {
        pressTimer = 0;
        // 标记一下，松手时那下 click 会落在遮罩上，需要拦掉
        pressClickGuard = performance.now() + 1500;
        if (navigator.vibrate) { try { navigator.vibrate(12); } catch (_) {} }
        openSheet(card.dataset.id);
      }, 520);
    }

    const grid = $('#grid');
    grid.addEventListener('touchstart', (e) => {
      if (e.touches.length !== 1) { cancelPress(); return; }
      const card = e.target.closest('.card');
      if (!card || e.target.closest('.card-fav')) { cancelPress(); return; }
      const t = e.touches[0];
      startPress(card, t.clientX, t.clientY);
    }, { passive: true });
    grid.addEventListener('touchmove', (e) => {
      if (!pressTimer || !pressStart) return;
      const t = e.touches[0];
      if (Math.abs(t.clientX - pressStart.x) > 10 || Math.abs(t.clientY - pressStart.y) > 10) cancelPress();
    }, { passive: true });
    grid.addEventListener('touchend', cancelPress, { passive: true });
    grid.addEventListener('touchcancel', cancelPress, { passive: true });

    grid.addEventListener('mousedown', (e) => {
      if (e.button !== 0 || e.target.closest('.card-fav')) return;
      const card = e.target.closest('.card');
      if (!card) return;
      startPress(card, e.clientX, e.clientY);
    });
    grid.addEventListener('mousemove', (e) => {
      if (!pressTimer || !pressStart) return;
      if (Math.abs(e.clientX - pressStart.x) > 10 || Math.abs(e.clientY - pressStart.y) > 10) cancelPress();
    });
    grid.addEventListener('mouseup', cancelPress);
    grid.addEventListener('mouseleave', cancelPress);
    grid.addEventListener('contextmenu', (e) => {
      const card = e.target.closest('.card');
      if (!card) return;
      e.preventDefault();
      cancelPress();
      openSheet(card.dataset.id);
    });

    // 长按弹层弹出后，松手那一下 click 会落在遮罩上把弹层关掉。
    // 只吞这一次、且只吞打中遮罩的 click，不能误伤弹层里的按钮
    document.addEventListener('click', (e) => {
      if (!pressClickGuard) return;
      const fresh = performance.now() < pressClickGuard;
      pressClickGuard = 0;
      if (!fresh || !e.target.closest('.sheet-mask')) return;
      e.preventDefault();
      e.stopPropagation();
    }, true);

    $('#sheet').addEventListener('click', (e) => {
      if (e.target.closest('[data-close]')) { closeSheet(); return; }
      const id = sheetId;
      if (e.target.closest('#actRecent')) { closeSheet(); if (id) removeRecent(id); return; }
      if (e.target.closest('#actDelete')) { closeSheet(); if (id) deleteStation(id); }
    });

    $('#addModal').addEventListener('click', (e) => {
      if (e.target.closest('[data-close]')) closeAddModal();
    });
    $('#addSave').addEventListener('click', submitAdd);
    $('#addName').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); $('#addUrl').focus(); }
    });
    $('#addUrl').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); submitAdd(); }
    });
    $('#menuBtn').addEventListener('click', () => setDrawer(!$('.sidebar').classList.contains('open')));
    $('#scrim').addEventListener('click', () => setDrawer(false));

    // 列表点击走事件委托，几千行也不用挂几千个监听
    $('#grid').addEventListener('click', (e) => {
      const card = e.target.closest('.card');
      if (!card) return;
      if (e.target.closest('.card-fav')) { toggleFav(card.dataset.id); return; }
      play(card.dataset.id);
    });

    // 全屏播放页
    $('#nowOpen').addEventListener('click', openNow);
    $('#npClose').addEventListener('click', () => setNowPage(false));
    $('#npPlay').addEventListener('click', togglePlay);
    $('#npPrev').addEventListener('click', () => step(-1));
    $('#npNext').addEventListener('click', () => step(1));
    $('#npFav').addEventListener('click', () => toggleFav(state.playing));
    $('#npRand').addEventListener('click', () => {
      const list = listCache.length ? listCache : state.stations;
      if (!list.length) return;
      const pick = list[Math.floor(Math.random() * list.length)];
      play(pick.id);
      toast(`随机播放：${pick.name}`);
    });
    $('#npVol').addEventListener('input', (e) => setVolume(+e.target.value / 100));
    $('#npMute').addEventListener('click', () => setVolume(state.volume > 0 ? 0 : 0.8));
    $('#npSleep').addEventListener('click', (e) => {
      e.stopPropagation();
      const p = $('#sleepPop');
      p.hidden = !p.hidden;
    });

    // 手机上向下滑动手感：滑过 70px 收起
    let ty = 0, tx = 0, tracking = false;
    const npEl = $('#nowPage');
    npEl.addEventListener('touchstart', (e) => {
      if (!npEl.classList.contains('open') || e.touches.length !== 1) return;
      if (e.target.closest('input, button')) { tracking = false; return; }
      tracking = true;
      ty = e.touches[0].clientY;
      tx = e.touches[0].clientX;
    }, { passive: true });
    npEl.addEventListener('touchend', (e) => {
      if (!tracking) return;
      tracking = false;
      const t = e.changedTouches[0];
      if (t.clientY - ty > 70 && Math.abs(t.clientX - tx) < 60) setNowPage(false);
    }, { passive: true });
    $('#sortSeg').addEventListener('click', (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      state.sort = b.dataset.sort;
      $$('#sortSeg button').forEach((x) => x.classList.toggle('active', x === b));
      render();
    });

    const q = $('#q');
    let qt = 0;
    q.addEventListener('input', () => {
      clearTimeout(qt);
      qt = setTimeout(() => {
        state.q = q.value.trim();
        $('.search').classList.toggle('has-q', !!state.q);
        render();
      }, 120);
    });
    $('#clearQ').addEventListener('click', () => {
      q.value = '';
      state.q = '';
      $('.search').classList.remove('has-q');
      render();
      q.focus();
    });

    $('#playBtn').addEventListener('click', togglePlay);
    $('#prevBtn').addEventListener('click', () => step(-1));
    $('#nextBtn').addEventListener('click', () => step(1));
    $('#randBtn').addEventListener('click', () => {
      const list = listCache.length ? listCache : state.stations;
      if (!list.length) return;
      const pick = list[Math.floor(Math.random() * list.length)];
      play(pick.id);
      toast(`随机播放：${pick.name}`);
    });
    $('#favBtn').addEventListener('click', () => state.playing && toggleFav(state.playing));

    $('#vol').addEventListener('input', (e) => setVolume(+e.target.value / 100));
    $('#muteBtn').addEventListener('click', () => {
      setVolume(state.volume > 0 ? 0 : 0.8);
    });

    $('#sleepBtn').addEventListener('click', (e) => {
      e.stopPropagation();
      const p = $('#sleepPop');
      p.hidden = !p.hidden;
    });
    $('#sleepPop').addEventListener('click', (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      setSleep(+b.dataset.min);
      $('#sleepPop').hidden = true;
    });
    document.addEventListener('click', (e) => {
      if (!e.target.closest('#sleepPop') && !e.target.closest('#sleepBtn') && !e.target.closest('#npSleep')) {
        $('#sleepPop').hidden = true;
      }
    });

    audio.addEventListener('error', () => {
      if (!suspended && curSources.length) nextSource();
    });
    audio.addEventListener('pause', () => setPlayingIcon(false));
    audio.addEventListener('playing', () => { setLoading(false); setPlayingIcon(true); });
    audio.addEventListener('waiting', () => setLoading(true));
    audio.addEventListener('stalled', () => setLoading(true));

    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') {
        if (!$('#addModal').hidden) { closeAddModal(); return; }
        if (!$('#sheet').hidden) { closeSheet(); return; }
        setNowPage(false); setDrawer(false);
      }
      if (e.target.tagName === 'INPUT') {
        if (e.key === 'Escape') e.target.blur();
        return;
      }
      if (e.code === 'Space') { e.preventDefault(); togglePlay(); }
      else if (e.key === '/') { e.preventDefault(); $('#q').focus(); }
      else if (e.key === 'ArrowRight' && e.altKey) step(1);
      else if (e.key === 'ArrowLeft' && e.altKey) step(-1);
    });

    window.addEventListener('resize', resizeViz);
    // 横竖屏切换时卡片结构不同，重铺一次
    if (MOBILE.addEventListener) MOBILE.addEventListener('change', () => render());
    initScroll();
  }

  function markActive() {
    const v = state.view;
    $$('#navMain .nav-item').forEach((b) => b.classList.toggle('active', v.type === b.dataset.view));
    $$('#navCats .nav-item').forEach((b) => b.classList.toggle('active', v.type === 'cat' && v.cat === b.dataset.cat));

    const strip = $('#chips');
    $$('#chips .chip').forEach((b) => {
      if (b.dataset.view === 'add') { b.classList.remove('active'); return; }
      const on = v.type === 'cat'
        ? (b.dataset.view === 'cat' && b.dataset.cat === v.cat)
        : (b.dataset.view === v.type);
      b.classList.toggle('active', on);
      if (on) {
        const cr = strip.getBoundingClientRect(), br = b.getBoundingClientRect();
        if (br.left < cr.left + 6 || br.right > cr.right - 6) {
          strip.scrollTo({
            left: strip.scrollLeft + (br.left - cr.left) - cr.width / 2 + br.width / 2,
            behavior: 'smooth',
          });
        }
      }
    });
  }

  function setView(v) {
    state.view = v;
    markActive();
    $('.content').scrollTop = 0;
    render();
  }

  /* ---------------- 启动 ---------------- */
  window.__radio = { audio, state, list: () => listCache };
  // 安卓通知栏按钮回调到这里
  window.__radioToggle = function () {
    if (!curStation) return;
    if (!audio.paused) pause();
    else if (state.playing === curStation.id) resume(); // 暂停已释放连接，resume 会重连当前音源
    else play(curStation.id);
  };
  resizeViz();
  bind();
  boot().catch((e) => {
    console.error(e);
    $('#brandSub').textContent = '数据加载失败';
    toast('数据加载失败，请检查本地服务是否运行', true);
  });
})();
