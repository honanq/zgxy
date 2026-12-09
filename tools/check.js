#!/usr/bin/env node
// 没有编译器时的手工校验器：
//   1) 抹掉注释与字符串字面量后检查 {} () [] 配平
//   2) 统计 @interface / @implementation / @end
//   3) 列出 .h 里声明但 .mm 里没实现的方法（按选择器首段匹配）
//   4) 列出调用了但没声明没实现的选择器（粗查，忽略系统 API）
// 用法: node tools/check.js

const fs = require('fs');
const path = require('path');

const files = ['Tweak.x', 'SkipEngine.mm', 'SkipEngine.h'];

function strip(src) {
  let out = '';
  let i = 0;
  const n = src.length;
  while (i < n) {
    const c = src[i];
    const d = src[i + 1];
    if (c === '/' && d === '/') {                       // 行注释
      while (i < n && src[i] !== '\n') i++;
      continue;
    }
    if (c === '/' && d === '*') {                       // 块注释
      i += 2;
      while (i < n && !(src[i] === '*' && src[i + 1] === '/')) i++;
      i += 2;
      continue;
    }
    if (c === '"' || (c === '@' && d === '"')) {        // 字符串字面量
      if (c === '@') { out += ' '; i++; }
      i++;
      while (i < n) {
        if (src[i] === '\\') { i += 2; continue; }
        if (src[i] === '"') { i++; break; }
        i++;
      }
      out += '""';
      continue;
    }
    if (c === "'") {                                    // 字符字面量
      i++;
      while (i < n) {
        if (src[i] === '\\') { i += 2; continue; }
        if (src[i] === "'") { i++; break; }
        i++;
      }
      out += "' '";
      continue;
    }
    out += c;
    i++;
  }
  return out;
}

const PAIRS = { '{': '}', '(': ')', '[': ']' };
const CLOSE = { '}': '{', ')': '(', ']': '[' };

function balance(name, clean) {
  const stack = [];
  const lines = clean.split('\n');
  for (let ln = 0; ln < lines.length; ln++) {
    const line = lines[ln];
    for (let k = 0; k < line.length; k++) {
      const ch = line[k];
      if (PAIRS[ch]) stack.push({ ch, ln: ln + 1, at: k + 1 });
      else if (CLOSE[ch]) {
        const top = stack.pop();
        if (!top || top.ch !== CLOSE[ch]) {
          return { ok: false, msg: `${name}:${ln + 1}:${k + 1} 多余的 ${ch}` + (top ? `（栈顶是 ${top.ch} @${top.ln}:${top.at}）` : '') };
        }
      }
    }
  }
  if (stack.length) {
    const t = stack[stack.length - 1];
    return { ok: false, msg: `${name}: 未闭合的 ${t.ch}（第 ${t.ln} 行第 ${t.at} 列），还剩 ${stack.length} 层` };
  }
  return { ok: true };
}

// 提取方法实现名（取选择器第一段，够粗查了）
function methodNames(clean, kind) {
  const names = new Set();
  const re = /^\s*[-+]\s*\(([^)]*)\)\s*([A-Za-z_][\w]*)/gm;
  let m;
  while ((m = re.exec(clean))) names.add(m[2]);
  return names;
}

let fail = 0;
const clean = {};
for (const f of files) {
  const src = fs.readFileSync(f, 'utf8');
  clean[f] = strip(src);
  const b = balance(f, clean[f]);
  if (!b.ok) { console.log('✗ ' + b.msg); fail++; }
  else console.log(`✓ ${f.padEnd(14)} 括号配平（${src.split('\n').length} 行）`);
}

// @interface / @implementation / @end
for (const f of ['Tweak.x', 'SkipEngine.mm', 'SkipEngine.h']) {
  const c = clean[f];
  const ni = (c.match(/@interface/g) || []).length;
  const nim = (c.match(/@implementation/g) || []).length;
  const ne = (c.match(/@end/g) || []).length;
  if (ni + nim !== ne) {
    console.log(`✗ ${f}: @interface ${ni} + @implementation ${nim} 但 @end ${ne}`);
    fail++;
  }
}

// .h 声明 vs .mm 实现
const hNames = methodNames(clean['SkipEngine.h']);
const mmNames = methodNames(clean['SkipEngine.mm']);
const missing = [...hNames].filter((n) => !mmNames.has(n));
if (missing.length) {
  console.log('✗ 头文件声明但没有实现（按首段匹配）: ' + missing.join(', '));
  fail++;
} else {
  console.log(`✓ 头文件 ${hNames.size} 个方法全部有实现`);
}

// 新增 API 必须在 .h 里
for (const need of ['autoCompleteDocument', 'autoCompleteSection', 'stopAuto', 'typeForResource', 'percentForResource']) {
  if (!hNames.has(need)) { console.log(`✗ 头文件缺 ${need}`); fail++; }
  if (!mmNames.has(need)) { console.log(`✗ 实现缺 ${need}`); fail++; }
}


// Tweak 侧必须声明并实现的长按入口
const twNames = methodNames(clean['Tweak.x']);
for (const need of ['twoFingerLong', 'doAll', 'doRefresh', 'doStop', 'reload']) {
  if (!twNames.has(need)) { console.log(`✗ Tweak.x 缺 ${need}`); fail++; }
}

// 引擎自检：关键路径串必须出现
const mm = fs.readFileSync('SkipEngine.mm', 'utf8');
if (!mm.includes('- (BOOL)autoRunning')) { console.log('✗ 实现缺 autoRunning getter'); fail++; }
for (const s of ['submits-resource', 'open-resource', 'percent', 'CTSNormalizePath', 'CTSFindPercent', 'autoTick']) {
  if (!mm.includes(s)) { console.log(`✗ 引擎里找不到 ${s}`); fail++; }
}


// 声明了但没实现 —— 会触发 -Wincomplete-implementation（配合 -Werror 就是编译失败）
// 注意：只认"行首的 - / + 且紧跟 ("，否则 CGRectMake(a + (b), ...) 这种会被误判
function splitMethods(text) {
  const declared = new Set();
  const defined = new Set();
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].replace(/^\s+/, '');
    if (!(trimmed.startsWith('- (') || trimmed.startsWith('+ ('))) continue;
    let buf = trimmed;
    let j = i;
    while (!/[;{]/.test(buf) && j + 1 < lines.length) {
      j++;
      buf += ' ' + lines[j].trim();
    }
    const cut = buf.search(/[;{]/);
    const sig = (cut >= 0 ? buf.slice(0, cut) : buf);
    const terminator = cut >= 0 ? buf[cut] : '';
    const afterType = sig.replace(/^[-+]\s*\([^)]*\)\s*/, '');
    const segs = (afterType.match(/[A-Za-z_][\w]*\s*:/g) || []).map((s) => s.replace(/\s*:$/, ''));
    const key = segs.length ? segs.join(':') + ':' : (afterType.match(/[A-Za-z_][\w]*/) || [''])[0];
    if (!key) continue;
    if (terminator === ';') declared.add(key);
    else if (terminator === '{') defined.add(key);
    i = j;
  }
  return { declared, defined };
}

const m = splitMethods(clean['SkipEngine.mm']);
const hollow = [...m.declared].filter((k) => !m.defined.has(k));
if (hollow.length) {
  console.log('✗ .mm 里声明但没实现（会 -Wincomplete-implementation 失败）: ' + hollow.join(', '));
  fail++;
} else {
  console.log(`✓ SkipEngine.mm 声明 ${m.declared.size} 个方法全部有实现`);
}

const mt = splitMethods(clean['Tweak.x']);
const hollowT = [...mt.declared].filter((k) => !mt.defined.has(k));
if (hollowT.length) {
  console.log('✗ Tweak.x 里声明但没实现: ' + hollowT.join(', '));
  fail++;
}

console.log(fail === 0 ? '\n全部通过' : `\n${fail} 项有问题`);
process.exit(fail === 0 ? 0 : 1);
