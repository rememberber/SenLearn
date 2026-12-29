/* Render exact UI exports and exercise the meaningful boundaries of the prototype.
   Run with the bundled Node runtime + NODE_PATH, after starting a local HTTP server. */
const { chromium } = require('playwright');
const fs = require('node:fs/promises');
const path = require('node:path');
const assert = require('node:assert/strict');
const root = __dirname;
const base = process.env.FOREST_PLAY_URL || 'http://127.0.0.1:8765/docs/ui-ux/forest-play/';
const boardId = 'f6433cae-2f6f-4eda-a93a-3128c92a4c1c';
const scenes = [
  ['reading', 'forest-play-reading', '阅读入口', '书页旁的小树邀请，不打断自由点读。'],
  ['hunt', 'forest-play-hunt', '听音寻词', '听题后在原页找词，答案不提前显示。'],
  ['found', 'forest-play-found', '找到后的回应', '长出一片叶子，由孩子主动继续。'],
  ['reward', 'forest-play-reward', '森林初遇贴纸', '三个发现，一张贴纸；回到书页是主操作。'],
];
async function main() {
  const browser = await chromium.launch({channel:'msedge',headless:true});
  try {
    const context = await browser.newContext({viewport:{width:1440,height:1080},deviceScaleFactor:1});
    const page = await context.newPage();
    const errors=[]; page.on('pageerror',e=>errors.push(e.message));
    const manifest=[];
    for (const [i,[scene,id,title,caption]] of scenes.entries()) {
      await page.goto(`${base}?preview=${scene}`);
      await page.locator('.illustration').evaluate(img=>img.decode());
      await page.locator('.tree-character').first().evaluate(img=>img.decode());
      await page.evaluate(()=>document.fonts.ready);
      // Reduced motion is active for reproducible found-state placement.
      await page.emulateMedia({reducedMotion:'reduce'});
      const file=`0${i+1}-${scene}.png`;
      await page.screenshot({path:path.join(root,file)});
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),1440);
      manifest.push({id,title,caption,output:file,src:file,href:file,imagePath:path.join(root,file),boardId,routeName:'Deterministic SVG + HTML/CSS + browser export',showCaptions:true,prompt:`Single SenLearn iPad app screen, 1440×1080; ${scene}. Preserve existing brand tree paths and forest-lesson.png. Exact Chinese and English labels composed in HTML. No generated bitmap, points, ranking or timed penalty.`});
    }
    assert.equal(await page.evaluate(()=>localStorage.getItem('senlearn.forest-play.v1')),null,'Preview fixtures must not award stickers');
    await page.goto(base);
    await page.locator('#start').click();
    await page.locator('#stop').click();
    await page.locator('[data-word="seed"]').click();
    assert.match(await page.locator('#message').innerText(),/先听听题目/,'Stopping playback cannot complete a question');
    assert.equal(await page.locator('#selection').innerText(),'听一听，找一找','Active question cannot reveal the target');
    await page.locator('#question').click();
    await page.waitForFunction(()=>document.querySelector('#audio-status').textContent.includes('播放结束'));
    await page.locator('[data-word="tree"]').click();
    assert.match(await page.locator('#message').innerText(),/再听一次/);
    await page.locator('#hint').click();
    assert.equal(await page.locator('[data-word="seed"]').getAttribute('class'),'word hint');
    await page.locator('[data-word="seed"]').click();
    assert.match(await page.locator('#message').innerText(),/跟着提示/);
    assert.equal(await page.locator('.progress-leaves .done').count(),1);
    for(const word of ['squirrel','tree']) {
      await page.locator('#next').click();
      await page.waitForFunction(()=>document.querySelector('#audio-status').textContent.includes('播放结束'));
      await page.locator(`[data-word="${word}"]`).click();
    }
    await page.locator('#next').click();
    assert.equal(await page.locator('#reward').isVisible(),true);
    const saved=await page.evaluate(()=>JSON.parse(localStorage.getItem('senlearn.forest-play.v1')));
    assert.equal(saved.sticker,'forest-first-meeting'); assert.equal(saved.lastSession.length,3);
    assert.equal(saved.lastSession[0].helped,true); assert.equal(saved.lastSession[0].tries,1);
    await page.locator('#return').click();
    assert.equal(await page.locator('#start').isVisible(),true);
    await page.locator('#motion').click(); await page.reload();
    assert.equal(await page.locator('#motion').getAttribute('aria-pressed'),'true');
    assert.match(await page.locator('#gentle-note').innerText(),/已经有一张贴纸/);
    for(const width of [320,390,768,1024]) {
      await page.setViewportSize({width,height:844});
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width,`Overflow at ${width}px`);
    }
    await page.setViewportSize({width:390,height:844});
    await page.goto(`${base}?preview=hunt`);
    await page.screenshot({path:path.join(root,'preview-mobile.png'),fullPage:true});
    // A failed audio request must never unlock an answer.
    await page.route('**/audio/seed.wav',route=>route.abort());
    await page.goto(base); await page.locator('#start').click();
    await page.waitForFunction(()=>document.querySelector('#audio-status').textContent.includes('声音暂不可用'));
    await page.locator('[data-word="seed"]').click();
    assert.equal(await page.locator('#next').count(),0);
    assert.equal(errors.length,0,errors.join('\n'));
    await fs.writeFile(path.join(root,'manifest.json'),JSON.stringify(manifest,null,2)+'\n');
    await fs.writeFile(path.join(root,'verification.json'),JSON.stringify({verifiedAt:new Date().toISOString(),browser:'Headless Microsoft Edge / Playwright',desktop:[1440,1080],widthChecks:[320,390,768,1024],passed:['four deterministic exports','preview does not save rewards','stopped playback cannot complete a task','answer hidden during hunt','wrong answer and help','three-question completion','single sticker persisted','assistance tracked separately','return to reading','reload restores preferences and sticker','responsive widths','missing audio does not unlock answers','no uncaught page errors']},null,2)+'\n');
    console.log('Verified: 13 checks; 4 desktop exports + 1 mobile preview.');
  } finally { await browser.close(); }
}
main().catch(e=>{console.error(e);process.exitCode=1});
