'use strict';

// ─────────────────────────── CONFIG
const CFG = {
  url: 'https://zxg54rimjukxthvn2uk6lsfkri0xbslq.lambda-url.us-east-1.on.aws/',
  pageSize: 20,
};

// ─────────────────────────── STATE
const S = {
  view: 'indicadores',
  charts: {},
  stats: null,       // datos cargados una sola vez al inicio
  users: [],
  cursorStack: [],
  nextCursor: null,
  searchMode: null,  // 'id' | 'field' | 'list'
};

// ─────────────────────────── HELPERS
const $ = id => document.getElementById(id);
const $$ = s => document.querySelectorAll(s);
const el = (tag, cls) => Object.assign(document.createElement(tag), { className: cls || '' });

// ─────────────────────────── API
async function api(action, params = {}) {
  const res = await fetch(CFG.url, {
    method:  'POST',
    headers: { 'Content-Type': 'application/json' },
    body:    JSON.stringify({ action, params }),
  });

  const data = await res.json();
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return data;
}

// ─────────────────────────── BOOT
document.addEventListener('DOMContentLoaded', () => {
  feather.replace();
  initNav();
  initSearchBar();
  initModals();
  initChartSelector();
  loadStats();
});

// ─────────────────────────── NAV
function initNav() {
  $$('.nav-tab').forEach(btn => {
    btn.addEventListener('click', () => switchView(btn.dataset.view));
  });
}

function switchView(view) {
  S.view = view;
  $$('.nav-tab').forEach(b => b.classList.toggle('active', b.dataset.view === view));
  $$('.view').forEach(v => v.classList.toggle('active', v.id === `view-${view}`));
}

// ─────────────────────────── STATS
// Unica llamada a la API al iniciar la aplicacion
async function loadStats() {
  renderStatSkeletons();
  try {
    const { stats } = await api('get_stats');
    S.stats = stats;
    renderStatCards(stats);
  } catch (e) {
    toast(e.message, 'error');
  }
}

const STAT_DEFS = [
  { key: 'total_users',           fmt: v => v.toLocaleString(), label: 'Total Usuarios',   icon: 'users',       c: '--blue'   },
  { key: 'churn_rate',            fmt: v => v + '%',            label: 'Tasa de Churn',    icon: 'user-minus',  c: '--accent' },
  { key: 'avg_watch_time_minutes',fmt: v => v + ' min',         label: 'Tiempo Promedio',  icon: 'clock',       c: '--purple' },
  { key: 'avg_rating',            fmt: v => v + ' / 5',         label: 'Rating Promedio',  icon: 'star',        c: '--amber'  },
  { key: 'avg_completion_rate',   fmt: v => v + '%',            label: 'Completitud',      icon: 'check-circle',c: '--green'  },
  { key: 'avg_sessions_per_week', fmt: v => v,                  label: 'Sesiones / Semana',icon: 'play-circle', c: '--teal'   },
];

function renderStatSkeletons() {
  $('stat-grid').innerHTML = STAT_DEFS.map(d => `
    <div class="stat-card" style="--c-accent: var(${d.c})">
      <div class="stat-icon"><i data-feather="${d.icon}"></i></div>
      <div class="stat-value"><span class="skel" style="width:70px;height:1.3rem;">&nbsp;</span></div>
      <div class="stat-label">${d.label}</div>
    </div>`).join('');
  feather.replace();
}

function renderStatCards(s) {
  $('stat-grid').innerHTML = STAT_DEFS.map(d => `
    <div class="stat-card anim" style="--c-accent: var(${d.c})">
      <div class="stat-icon"><i data-feather="${d.icon}"></i></div>
      <div class="stat-value">${d.fmt(s[d.key] ?? 0)}</div>
      <div class="stat-label">${d.label}</div>
    </div>`).join('');
  feather.replace();
}

// ─────────────────────────── CHART SELECTOR
// Todos los datos ya estan en S.stats — cero llamadas adicionales a la API

const CHART_LABELS = {
  subscription: 'Tipos de Suscripcion',
  country:      'Top 15 Paises',
  genre:        'Generos Favoritos',
  device:       'Dispositivos Primarios',
};

function initChartSelector() {
  $('chart-select').addEventListener('change', function () {
    const chartType = this.value;
    if (!chartType) return;
    renderChartPanel(chartType);
  });
}

function renderChartPanel(chartType) {
  if (!S.stats) {
    setChartError('Los datos aun no estan listos. Espera un momento.');
    return;
  }

  const label = CHART_LABELS[chartType];
  $('chart-panel-inner').innerHTML = `
    <div class="chart-card-top">
      <span class="chart-label">${label}</span>
    </div>
    <div class="${chartType === 'country' ? 'chart-wrap-tall' : 'chart-wrap'}">
      <canvas id="chart-main"></canvas>
    </div>`;

  const renders = {
    subscription: () => renderDonut('main', S.stats.by_subscription),
    country:      () => renderHBar('main',  S.stats.by_country),
    genre:        () => renderBar('main',   S.stats.by_genre),
    device:       () => renderDonut('main', S.stats.by_device),
  };

  renders[chartType]?.();
}

function setChartError(msg) {
  $('chart-panel-inner').innerHTML = `
    <div class="empty-state" style="height:260px">
      <i data-feather="alert-circle"></i>
      <span>${msg}</span>
    </div>`;
  feather.replace();
}

// ─────────────────────────── CHARTS
Chart.defaults.color         = '#6e7592';
Chart.defaults.borderColor   = '#1b1e28';
Chart.defaults.font.family   = "'IBM Plex Sans', sans-serif";
Chart.defaults.font.size     = 11;

const PALETTE = [
  'rgba(217,80,60,.72)',  'rgba(74,158,255,.72)', 'rgba(52,199,138,.72)',
  'rgba(245,164,33,.72)', 'rgba(154,127,230,.72)','rgba(61,214,192,.72)',
  'rgba(240,98,146,.72)', 'rgba(174,213,129,.72)',
];
const STROKE = [
  '#d9503c','#4a9eff','#34c78a','#f5a421','#9a7fe6','#3dd6c0','#f06292','#aed581',
];

function killChart(key) {
  if (S.charts[key]) { S.charts[key].destroy(); S.charts[key] = null; }
}

function renderCharts(s) {
  renderDonut('subscription', s.by_subscription);
  renderHBar('country', s.by_country);
  renderBar('genre', s.by_genre);
  renderDonut('device', s.by_device);
}

function renderDonut(key, data) {
  killChart(key);
  const labels = Object.keys(data), vals = Object.values(data);
  S.charts[key] = new Chart($(`chart-${key}`), {
    type: 'doughnut',
    data: { labels, datasets: [{ data: vals, backgroundColor: PALETTE, borderColor: '#12141a', borderWidth: 2 }] },
    options: {
      responsive: true, maintainAspectRatio: false,
      cutout: '62%',
      plugins: {
        legend: { position: 'bottom', labels: { padding: 14, boxWidth: 10, font: { size: 10 } } },
      },
    },
  });
}

function renderHBar(key, data) {
  killChart(key);
  const labels = Object.keys(data).slice(0, 12), vals = labels.map(k => data[k]);
  S.charts[key] = new Chart($(`chart-${key}`), {
    type: 'bar',
    data: { labels, datasets: [{ data: vals, backgroundColor: 'rgba(74,158,255,.55)', borderColor: '#4a9eff', borderWidth: 1, borderRadius: 3 }] },
    options: {
      indexAxis: 'y',
      responsive: true, maintainAspectRatio: false,
      plugins: { legend: { display: false } },
      scales: { x: { grid: { color: '#1b1e28' } }, y: { grid: { display: false } } },
    },
  });
}

function renderBar(key, data) {
  killChart(key);
  const labels = Object.keys(data), vals = Object.values(data);
  S.charts[key] = new Chart($(`chart-${key}`), {
    type: 'bar',
    data: { labels, datasets: [{ data: vals, backgroundColor: PALETTE, borderColor: STROKE, borderWidth: 1, borderRadius: 3 }] },
    options: {
      responsive: true, maintainAspectRatio: false,
      plugins: { legend: { display: false } },
      scales: { y: { grid: { color: '#1b1e28' } }, x: { grid: { display: false } } },
    },
  });
}

// ─────────────────────────── SEARCH BAR
const FIELD_VALUES = {
  country:           ['USA','India','Canada','UK','Germany','France','Brazil','Japan','Australia','Mexico','South Korea','Spain','Italy','Argentina','Netherlands'],
  subscription_type: ['Basic','Standard','Premium'],
  primary_device:    ['Laptop','Tablet','Smart TV','Smartphone'],
  favorite_genre:    ['Action','Comedy','Drama','Documentary','Sci-Fi','Romance','Thriller','Horror','Animation'],
  gender:            ['Male','Female','Other'],
  churned:           ['Yes','No'],
  payment_method:    ['PayPal','Credit Card','Debit Card','Bank Transfer'],
};

function initSearchBar() {
  const fieldSel  = $('sf-field');
  const valInput  = $('sf-value');
  const valSelect = $('sf-value-select');

  fieldSel.addEventListener('change', () => {
    const f = fieldSel.value;
    if (f && FIELD_VALUES[f]) {
      valSelect.innerHTML = '<option value="">-- Seleccionar --</option>' +
        FIELD_VALUES[f].map(v => `<option value="${v}">${v}</option>`).join('');
      valInput.style.display  = 'none';
      valSelect.style.display = '';
    } else {
      valInput.style.display  = '';
      valSelect.style.display = 'none';
      valInput.value = '';
    }
  });

  $('btn-search-id').addEventListener('click', () => {
    const id = $('search-id').value.trim();
    if (!id) return;
    doSearchById(id);
  });
  $('search-id').addEventListener('keydown', e => { if (e.key === 'Enter') $('btn-search-id').click(); });

  $('btn-search-field').addEventListener('click', () => {
    const field = fieldSel.value;
    const value = FIELD_VALUES[field] ? valSelect.value : valInput.value.trim();
    if (!field || !value) { toast('Selecciona un campo y un valor', 'error'); return; }
    doSearchByField(field, value);
  });

  $('btn-list-all').addEventListener('click', () => {
    S.cursorStack = [];
    S.nextCursor  = null;
    listUsers(null);
  });
}

// ─────────────────────────── ACTIONS

async function doSearchById(userId) {
  switchView('buscar');
  S.searchMode = 'id';
  setTableLoading();
  try {
    const { user } = await api('get_user', { user_id: userId });
    S.users = [user];
    renderTable([user]);
    updateTableMeta(`Resultado: "${userId}"`, 1);
    setPagination(null, false);
  } catch (e) {
    toast(e.message, 'error');
    renderEmpty(`No se encontro el usuario "${userId}"`);
  }
}

async function doSearchByField(field, value) {
  switchView('buscar');
  S.searchMode = 'field';
  S.cursorStack = []; S.nextCursor = null;
  setTableLoading();
  try {
    const data = await api('search', { field, value, limit: CFG.pageSize });
    S.users = data.users;
    renderTable(data.users);
    updateTableMeta(`${field} = "${value}"`, data.count);
    setPagination(null, false);
  } catch (e) {
    toast(e.message, 'error');
    renderEmpty('Error en la busqueda');
  }
}

async function listUsers(cursor = null) {
  switchView('buscar');
  S.searchMode = 'list';
  setTableLoading();
  try {
    const params = { limit: CFG.pageSize };
    if (cursor) params.start_after = cursor;
    const data = await api('list_users', params);
    S.users      = data.users;
    S.nextCursor = data.next_cursor;
    renderTable(data.users);
    updateTableMeta('Todos los usuarios', data.count);
    setPagination(data.next_cursor, cursor !== null);
  } catch (e) {
    toast(e.message, 'error');
    renderEmpty('Error al cargar usuarios');
  }
}

// ─────────────────────────── TABLE

const COLS = [
  { key: 'user_id',                label: 'ID Usuario',   cls: 'uid'  },
  { key: 'age',                    label: 'Edad'                       },
  { key: 'gender',                 label: 'Genero'                     },
  { key: 'country',                label: 'Pais'                       },
  { key: 'subscription_type',      label: 'Suscripcion'               },
  { key: 'favorite_genre',         label: 'Genero Fav.'               },
  { key: 'primary_device',         label: 'Dispositivo'               },
  { key: 'avg_watch_time_minutes', label: 'Watch Time'                },
  { key: 'churned',                label: 'Churned'                   },
];

function renderTable(users) {
  $('t-head').innerHTML = '<tr>' + COLS.map(c => `<th>${c.label}</th>`).join('') + '</tr>';

  if (!users || !users.length) { renderEmpty('Sin resultados'); return; }

  $('t-body').innerHTML = users.map(u => `
    <tr class="anim" onclick='showUserModal(${JSON.stringify(JSON.stringify(u))})'>
      ${COLS.map(c => `<td class="${c.cls||''}">${fmtCell(c.key, u[c.key])}</td>`).join('')}
    </tr>`).join('');
}

function fmtCell(key, v) {
  if (v === undefined || v === null) return '<span style="color:var(--text-muted)">—</span>';
  if (key === 'subscription_type') return `<span class="badge b-${v.toLowerCase()}">${v}</span>`;
  if (key === 'churned')           return `<span class="badge b-${v.toLowerCase()}">${v}</span>`;
  if (key === 'avg_watch_time_minutes') return v + ' min';
  return String(v);
}

function setTableLoading() {
  $('t-body').innerHTML = `<tr><td colspan="9"><div class="loading-state">
    <div class="spinner"></div><span class="spinner-label">Cargando...</span>
  </div></td></tr>`;
}

function renderEmpty(msg) {
  $('t-body').innerHTML = `<tr><td colspan="9"><div class="empty-state">
    <i data-feather="inbox"></i><span>${msg}</span>
  </div></td></tr>`;
  feather.replace();
}

function updateTableMeta(ctx, count) {
  $('table-meta').textContent = `${ctx} — ${count} registro${count !== 1 ? 's' : ''}`;
}

// ─────────────────────────── PAGINATION

function setPagination(nextCursor, hasPrev) {
  const btnPrev = $('btn-prev');
  const btnNext = $('btn-next');
  const lbl     = $('page-lbl');

  const page = S.cursorStack.length + 1;
  lbl.textContent = `Pag. ${page}`;

  btnPrev.disabled = !hasPrev;
  btnNext.disabled = !nextCursor;

  btnNext.onclick = () => {
    if (!S.nextCursor) return;
    S.cursorStack.push(S.cursorStack.length === 0 ? null : S.users[S.users.length - 1]?.user_id);
    listUsers(S.nextCursor);
  };

  btnPrev.onclick = () => {
    const prev = S.cursorStack.pop() ?? null;
    listUsers(prev);
  };
}

// ─────────────────────────── USER MODAL

function showUserModal(userJson) {
  const u = JSON.parse(userJson);
  $('m-uid').textContent = u.user_id;

  const profile = [
    { l: 'Edad',                   v: u.age,                      m: true  },
    { l: 'Genero',                 v: u.gender                             },
    { l: 'Pais',                   v: u.country                            },
    { l: 'Cuenta (meses)',         v: u.account_age_months,        m: true  },
    { l: 'Suscripcion',            v: u.subscription_type                  },
    { l: 'Fee Mensual',            v: u.monthly_fee != null ? '$' + u.monthly_fee : null, m: true },
    { l: 'Metodo de Pago',         v: u.payment_method                     },
    { l: 'Dispositivo Principal',  v: u.primary_device                     },
    { l: 'Dispositivos Usados',    v: u.devices_used,              m: true  },
    { l: 'Genero Favorito',        v: u.favorite_genre                     },
  ];

  const metrics = [
    { l: 'Tiempo Promedio (min)',   v: u.avg_watch_time_minutes,   m: true },
    { l: 'Sesiones / Semana',       v: u.watch_sessions_per_week,  m: true },
    { l: 'Sesiones Binge',          v: u.binge_watch_sessions,     m: true },
    { l: 'Tasa de Completitud (%)', v: u.completion_rate,          m: true },
    { l: 'Rating Dado',             v: u.rating_given != null ? u.rating_given + ' / 5' : null, m: true },
    { l: 'Interacciones',           v: u.content_interactions,     m: true },
    { l: 'CTR Recomendacion (%)',   v: u.recommendation_click_rate,m: true },
    { l: 'Dias Sin Login',          v: u.days_since_last_login,    m: true },
    { l: 'Churned',                 v: u.churned                          },
  ];

  function cellsHtml(arr) {
    return arr.map(f => `
      <div class="detail-cell">
        <div class="d-label">${f.l}</div>
        <div class="d-value ${f.m ? 'd-mono' : ''}">${f.v ?? '—'}</div>
      </div>`).join('');
  }

  $('m-body').innerHTML = `
    <div class="detail-section-label">Perfil</div>
    <div class="detail-grid">${cellsHtml(profile)}</div>
    <div class="detail-section-label">Metricas de Consumo</div>
    <div class="detail-grid">${cellsHtml(metrics)}</div>`;

  $('user-modal').classList.add('open');
}

// ─────────────────────────── MODAL INIT

function initModals() {
  // User modal close
  $('m-close').addEventListener('click', () => $('user-modal').classList.remove('open'));
  $('user-modal').addEventListener('click', e => { if (e.target === $('user-modal')) $('user-modal').classList.remove('open'); });

  // ESC key
  document.addEventListener('keydown', e => {
    if (e.key !== 'Escape') return;
    $$('.modal-backdrop.open').forEach(m => m.classList.remove('open'));
  });
}

// ─────────────────────────── TOAST

function toast(msg, type = 'info') {
  const icons = { error: 'alert-circle', success: 'check-circle', info: 'info' };
  const t = el('div', `toast t-${type}`);
  t.innerHTML = `<i data-feather="${icons[type]}"></i><span>${msg}</span>`;
  $('toast-stack').appendChild(t);
  feather.replace({ target: t });
  setTimeout(() => { t.style.transition = 'opacity .3s'; t.style.opacity = '0'; setTimeout(() => t.remove(), 320); }, 4200);
}

function hola(){
  console.log("Hola");
}
