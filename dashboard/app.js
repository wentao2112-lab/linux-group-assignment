/* logops 看板前端
 * 数据来源（按优先级，全部由 analyze.sh 产出到宿主 out/ 目录）：
 *   1) ../report/summary.json  —— 推荐契约，字段见 docs/05-接口约定与协作.md
 *   2) ../report/summary.csv   —— 退化契约，两列 metric,value
 *   3) 都没有 → 显示「暂无数据」，绝不编造数字
 * 说明：本文件不使用任何外部库，现场断网也能渲染。
 */
'use strict';

const NUM = new Intl.NumberFormat('zh-CN');

const $ = (id) => document.getElementById(id);

function fmt(n) {
  return n === null || n === undefined || Number.isNaN(Number(n)) ? '—' : NUM.format(Number(n));
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

/* ---------------- 数据加载 ---------------- */

async function fetchJSON(url) {
  const res = await fetch(url, { cache: 'no-store' });
  if (!res.ok) throw new Error('HTTP ' + res.status);
  return res.json();
}

async function fetchCSV(url) {
  const res = await fetch(url, { cache: 'no-store' });
  if (!res.ok) throw new Error('HTTP ' + res.status);
  return parseMetricCSV(await res.text());
}

/* 把 "指标,数值" 形式的 summary.csv 归一化成与 summary.json 相同的结构 */
function parseMetricCSV(text) {
  const rows = text.trim().split(/\r?\n/).filter(Boolean)
    .map((line) => line.split(',').map((c) => c.trim().replace(/^"|"$/g, '')));
  if (rows.length < 2) throw new Error('csv 行数不足');

  const header = rows[0].map((h) => h.toLowerCase());
  const keyIdx = header.findIndex((h) => /metric|指标|item|名称/.test(h));
  const valIdx = header.findIndex((h) => /value|数值|count|数量/.test(h));
  if (keyIdx < 0 || valIdx < 0) throw new Error('csv 表头必须是 metric,value');

  const map = {};
  rows.slice(1).forEach((r) => { map[r[keyIdx]] = r[valIdx]; });

  const pick = (...names) => {
    for (const n of names) {
      const hit = Object.keys(map).find((k) => k.toLowerCase() === n.toLowerCase());
      if (hit !== undefined) return Number(String(map[hit]).replace(/[^\d.-]/g, ''));
    }
    return null;
  };

  return {
    csv_mode: true,                     // 退化模式：只有 4 个 KPI 可用
    generated_at: '',                  // analyze.sh 不写墙钟时间（保证同输入同输出）
    total: pick('total', '总请求', '总请求数', 'requests'),
    unique_ips: pick('unique_ips', '独立ip', '独立IP', 'ips'),
    five_xx: pick('5xx', '5xx 错误', '5xx错误数'),
    peak_hour: pick('peak_hour', '高峰时段'),
    top_pages: [],
    status: {},
    hourly: [],
  };
}

async function loadData() {
  const errors = [];
  for (const loader of [
    () => fetchJSON('../report/summary.json'),
    () => fetchCSV('../report/summary.csv'),
  ]) {
    try {
      return await loader();
    } catch (err) {
      errors.push(err.message);
    }
  }
  throw new Error(errors.join(' / '));
}

/* ---------------- 渲染 ---------------- */

function render(data) {
  const total = Number(data.total ?? 0);
  const five = Number(data.five_xx ?? data['5xx'] ?? 0);

  // 样例数据必须显式标记，避免把 demo 数字当成验收结果
  if (data.demo) document.body.classList.add('demo');

  $('kpi-total').textContent = data.total === null || data.total === undefined ? '—' : fmt(data.total);
  $('kpi-ips').textContent = data.unique_ips === null || data.unique_ips === undefined ? '—' : fmt(data.unique_ips);
  $('kpi-5xx').textContent = data.total ? ((five / total) * 100).toFixed(2) + '%' : fmt(five);
  // 统一成两位：JSON 里是 "09"，CSV 里被 Number() 过变成 9 —— 都补成 09
  $('kpi-peak').textContent = (data.peak_hour === null || data.peak_hour === undefined || data.peak_hour === '')
    ? '—'
    : String(data.peak_hour).padStart(2, '0') + ' 时';

  // analyze.sh 有意不写 generated_at（Issue 要求「同输入同输出」），
  // 所以这里用 log_file 兜底，避免右上角留一片空白。
  $('source').textContent = data.demo
    ? '⚠ 样例数据（非真实分析结果）'
    : (data.generated_at
        ? '生成于 ' + data.generated_at
        : (data.log_file ? '来源：' + short(data.log_file, 38) : '实时读取'));
  if (data.demo) {
    $('hint').textContent = '当前展示的是 tests/fixtures/summary.sample.json 的样例数据，仅用于前端联调。';
  } else if (data.csv_mode) {
    $('hint').textContent = '当前只读到 summary.csv（退化模式）：总请求 / 独立 IP / 5xx 占比 / 高峰时段可用；'
      + 'TOP10、状态码分布、小时趋势需要 out/summary.json 一并发布。';
  } else if (data.log_file) {
    $('hint').textContent = '数据来源：' + data.log_file;
  }

  renderTop(data.top_pages || []);
  renderStatus(data.status || {});
  renderHourly(data.hourly || []);
}

function renderTop(list) {
  const tbody = document.querySelector('#top-table tbody');
  if (!list.length) {
    tbody.innerHTML = '<tr><td colspan="3" class="empty">暂无数据（缺少 top_pages 字段）</td></tr>';
    return;
  }
  tbody.innerHTML = list.map((it, i) => (
    `<tr><td>${i + 1}</td><td title="${esc(it.url)}">${esc(short(it.url, 46))}</td>` +
    `<td class="num">${fmt(it.count)}</td></tr>`
  )).join('');
}

function renderStatus(map) {
  const ul = $('status-bars');
  const entries = Object.entries(map).map(([k, v]) => [k, Number(v)]).filter(([, v]) => !Number.isNaN(v));
  if (!entries.length) {
    ul.innerHTML = '<li class="empty">暂无数据</li>';
    return;
  }
  const max = Math.max(...entries.map(([, v]) => v)) || 1;
  ul.innerHTML = entries.map(([code, v]) => {
    const cls = code.startsWith('5') ? 'fill s5' : code.startsWith('4') ? 'fill s4' : 'fill';
    return `<li><span>${esc(code)}</span>` +
      `<span class="track"><span class="${cls}" style="width:${Math.max(2, (v / max) * 100)}%"></span></span>` +
      `<span class="n">${fmt(v)}</span></li>`;
  }).join('');
}

function renderHourly(list) {
  const box = $('hourly-chart');
  if (!list.length) {
    box.innerHTML = '<p class="empty">暂无数据（缺少 hourly 字段）</p>';
    return;
  }
  const max = Math.max(...list.map((h) => Number(h.count) || 0)) || 1;
  box.innerHTML = list.map((h) => {
    const hgt = Math.max(2, ((Number(h.count) || 0) / max) * 100);
    return `<div class="col" title="${esc(h.hour)} 时：${fmt(h.count)}">` +
      `<div class="bar" style="height:${hgt}%"></div><span class="lbl">${esc(h.hour)}</span></div>`;
  }).join('');
}

function short(s, n) {
  s = String(s);
  return s.length > n ? s.slice(0, n - 1) + '…' : s;
}

function emptyState(msg) {
  $('source').textContent = '暂无数据';
  $('hint').textContent =
    '还没有分析结果：请先在仓库根目录执行 ./analyze.sh，它会生成 out/report.md 与 out/summary.csv（或 summary.json）。' +
    (msg ? '（' + msg + '）' : '');
}

/* ---------------- 启动 ---------------- */

loadData().then(render).catch((err) => emptyState(err.message));
