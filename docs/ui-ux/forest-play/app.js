'use strict';
const $ = (selector) => document.querySelector(selector);
const words = ['seed', 'squirrel', 'tree'];
const icon = (name) => `<svg aria-hidden="true"><use href="#${name}"/></svg>`;
const tree = '<img class="tree-character" src="companion.svg" alt="">';
$('#companion').innerHTML = tree;
$('#sticker').innerHTML = tree;
const state = { mode: 'reading', index: 0, selected: 'seed', heard: false, helped: false, tries: 0, results: [], last: 'seed', audioID: 0, audio: null, pending: false, reduced: false };
const preview = new URLSearchParams(location.search).get('preview');
let stored = null;
try { stored = JSON.parse(localStorage.getItem('senlearn.forest-play.v1') || 'null'); } catch {}
try { state.reduced = localStorage.getItem('senlearn.forest-play.reduceMotion') === 'true'; } catch {}
document.body.classList.toggle('reduce-motion', state.reduced);
$('#motion').setAttribute('aria-pressed', String(state.reduced));

function stopAudio(message = '已停止') {
  state.audioID++;
  if (state.audio) { state.audio.onended = null; state.audio.onerror = null; state.audio.pause(); state.audio = null; }
  state.pending = false;
  $('#audio-status').textContent = message;
}
async function play(name, isQuestion = false) {
  stopAudio('正在准备声音');
  const request = state.audioID;
  state.last = name;
  const audio = new Audio(`audio/${name}.wav`);
  state.audio = audio;
  audio.playbackRate = 0.8;
  state.pending = true;
  if (isQuestion) state.heard = false;
  audio.onended = () => {
    if (state.audioID !== request) return;
    state.pending = false;
    state.audio = null;
    if (isQuestion && state.mode === 'hunt') { state.heard = true; $('#message').textContent = '现在，在书页上找一找。'; }
    $('#audio-status').textContent = '播放结束 · 可以再听一次';
  };
  audio.onerror = () => {
    if (state.audioID !== request) return;
    state.pending = false; state.audio = null;
    $('#audio-status').textContent = '声音暂不可用，请再试一次';
    if (isQuestion) { state.heard = false; $('#message').textContent = '还没有听到声音，点「再听一次」试试。'; }
  };
  try { await audio.play(); if (state.audioID === request) $('#audio-status').textContent = '正在播放 · 0.8×'; }
  catch { if (state.audioID !== request) return; audio.onerror(); }
}
function leaves() { return '<div class="progress-leaves" aria-label="已完成 ' + state.results.length + ' 个，共 3 个">' + words.map((_,i) => `<span class="${i<state.results.length?'done':i===state.index?'current':''}">${icon(i<state.results.length?'check':'leaf')}</span>`).join('') + '</div>'; }
function render() {
  const hunt = state.mode === 'hunt', found = state.mode === 'found', reward = state.mode === 'reward';
  $('#app').classList.toggle('playing', hunt);
  $('#app').classList.toggle('found-state', found);
  $('#reading').hidden = reward; $('#reward').hidden = !reward; $('#dock').hidden = reward;
  $('#back span').textContent = state.mode === 'reading' ? '返回点读' : '回到阅读';
  $('#selection-label').textContent = hunt ? '听音寻宝' : '当前单词';
  $('#selection').textContent = hunt ? '听一听，找一找' : state.selected;
  $('#hear-sentence').disabled = hunt || found;
  $('#hear-sentence').title = hunt || found ? '回到阅读后可以听整句' : '';
  document.querySelectorAll('.word').forEach(el => {
    el.classList.toggle('selected', state.mode === 'reading' && el.dataset.word === state.selected);
    el.classList.toggle('found', found && el.dataset.word === words[state.index]);
    el.classList.toggle('hint', hunt && state.helped && el.dataset.word === words[state.index]);
    el.setAttribute('aria-label', el.dataset.word);
  });
  if (state.mode === 'reading') {
    $('#eyebrow').textContent = '一起探索'; $('#message-title').innerHTML = '书里藏着<br>小小的发现。';
    $('#message').innerHTML = '和小树一起，<br>找找刚刚听到的词。';
    $('#task-area').innerHTML = `<button class="primary" id="start">${icon('spark')}玩一小关${icon('arrow')}</button><p class="task-meta">3 个小发现 · 不计时</p>`;
    $('#gentle-note').textContent = stored?.sticker ? '你的小森林里，已经有一张贴纸了。' : '不赶时间，随时回到阅读。';
    $('#start').onclick = start;
  } else if (hunt) {
    $('#eyebrow').textContent = `听音寻宝 · ${state.index + 1} / 3`;
    $('#message-title').innerHTML = '听到了吗？<br>它藏在哪里？';
    $('#message').textContent = state.heard ? '现在，在书页上找一找。' : '先听声音，再点书页上的词。';
    $('#task-area').innerHTML = `${leaves()}<button class="secondary" id="question">${icon('sound')}再听一次</button><button class="text-button" id="hint">给我一点提示</button>`;
    $('#gentle-note').textContent = '找错也没关系，我们再听听。';
    $('#question').onclick = () => play(words[state.index], true);
    $('#hint').onclick = () => { state.helped = true; render(); $('#message').textContent = '小树帮你圈出来了，点点看。'; };
  } else if (found) {
    $('#eyebrow').textContent = '又一个小发现';
    $('#message-title').innerHTML = `找到 ${words[state.index]} 了！`;
    $('#message').innerHTML = state.helped ? '跟着提示，<br>你找到它啦。' : state.tries > 0 ? '你又试了一次，<br>这次找到它啦。' : '这个词，<br>是你自己找到的。';
    $('#task-area').innerHTML = `${leaves()}<p class="feedback">小树长出了一片新叶子。</p><button class="primary" id="next">${state.index === 2?'收下小贴纸':'找下一个'}${icon('arrow')}</button>`;
    $('#gentle-note').textContent = '每一个小发现，都值得开心。';
    $('#next').onclick = next;
  } else if (reward) {
    $('#collected').innerHTML = words.map(word => `<button class="word-chip" data-listen="${word}">${icon('check')}${word}</button>`).join('');
    document.querySelectorAll('[data-listen]').forEach(el => el.onclick = () => play(el.dataset.listen));
  }
}
function start() { stopAudio('准备好，一起听听'); Object.assign(state,{mode:'hunt',index:0,heard:false,helped:false,tries:0,results:[]}); render(); play(words[0],true); }
function choose(word) {
  if (state.mode === 'reading') { state.selected = word; render(); play(word); return; }
  if (state.mode !== 'hunt') return;
  if (!state.heard) { $('#message').textContent = state.pending ? '先听完声音，再找找看。' : '点「再听一次」，先听听题目。'; return; }
  if (word !== words[state.index]) { state.tries++; $('#message').textContent = '再听一次，或者看看提示。'; return; }
  stopAudio('找到啦 · 随时可以重听');
  state.results.push({word,helped:state.helped,tries:state.tries}); state.selected = word; state.mode = 'found'; render(); $('#next').focus({preventScroll:true});
}
function next() {
  if (state.mode !== 'found') return;
  stopAudio();
  if (state.index < 2) { state.index++; state.mode='hunt'; state.heard=false; state.helped=false; state.tries=0; render(); play(words[state.index],true); }
  else {
    state.mode='reward';
    stored={sticker:'forest-first-meeting',words:[...words],lastSession:state.results,completedAt:new Date().toISOString()};
    if (!preview) { try { localStorage.setItem('senlearn.forest-play.v1',JSON.stringify(stored)); } catch { $('#reward-note').textContent='这次的小贴纸已收到；浏览器暂时无法保存。'; } }
    render(); $('#return').focus({preventScroll:true});
  }
}
function returnToReading() { stopAudio('本地示例声音 · 0.8×'); state.mode='reading'; render(); $('#start').focus({preventScroll:true}); }
document.querySelectorAll('.word').forEach(el => el.onclick = () => choose(el.dataset.word));
$('#hear-word').onclick = () => state.mode === 'hunt' ? play(words[state.index],true) : play(state.selected);
$('#hear-sentence').onclick = () => play(state.selected === 'squirrel' ? 'sentence-first' : 'sentence');
$('#replay').onclick = () => state.mode === 'hunt' ? play(words[state.index],true) : play(state.last);
$('#stop').onclick = () => stopAudio();
$('#back').onclick = () => { if (state.mode==='reading') { stopAudio(); location.href='../prototype/'; } else returnToReading(); };
$('#return').onclick = returnToReading; $('#again').onclick = start;
$('#motion').onclick = () => { state.reduced=!state.reduced; document.body.classList.toggle('reduce-motion',state.reduced); $('#motion').setAttribute('aria-pressed',String(state.reduced)); try{localStorage.setItem('senlearn.forest-play.reduceMotion',String(state.reduced));}catch{} };
document.addEventListener('visibilitychange',() => { if (document.hidden) stopAudio('已暂停 · 回来后可以重听'); });
window.addEventListener('pagehide',() => stopAudio());
document.addEventListener('keydown',event => { if(event.key==='Escape' && state.mode!=='reading') returnToReading(); });
// Bounded fixtures used only for deterministic design exports. No auto-play or reward writes.
if (preview==='hunt') Object.assign(state,{mode:'hunt',heard:true});
if (preview==='found') Object.assign(state,{mode:'found',selected:'seed',results:[{word:'seed',helped:false,tries:0}]});
if (preview==='reward') Object.assign(state,{mode:'reward',results:words.map(word=>({word,helped:false,tries:0}))});
render();
