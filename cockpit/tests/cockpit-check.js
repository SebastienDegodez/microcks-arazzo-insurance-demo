// Plays every scenario of every tab of the cockpit, prints each verdict, and takes screenshots:
// one per tab (light), the consumer and insurance tabs in dark too, and the architecture animation.
// The insurance tab drives the real orchestrator (:5180): its scenarios take up to 3 minutes each.
// Usage: node cockpit/tests/cockpit-check.js <outDir> [tabKey]   (Chrome must be installed: channel 'chrome')
// playwright-core is not vendored: npm i playwright-core somewhere, then PLAYWRIGHT_CORE=<that>/node_modules/playwright-core.
const { chromium } = require(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const OUT = process.argv[2], ONLY = process.argv[3];
(async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
  page.on('pageerror', e => console.log('PAGEERROR', e.message));
  page.on('console', m => m.type() === 'error' && console.log('CONSOLE', m.text()));
  await page.goto('http://localhost:8090/');
  await page.evaluate(() => localStorage.clear());
  await page.reload();
  await page.evaluate(() => { document.documentElement.dataset.theme = 'light'; });
  await page.click('#navItems button:not(.sub) >> nth=3');
  await page.waitForSelector('.tab');
  const tabs = (await page.$$eval('.tab', ts => ts.map(t => t.dataset.group))).filter(k => !ONLY || k === ONLY);
  for (const key of tabs) {
    await page.click(`.tab[data-group="${key}"]`);
    const rows = await page.$$(`.group[data-group="${key}"] .scenario`);
    for (const row of rows) {
      const t = await row.$eval('.title', e => e.textContent);
      await (await row.$('.btn.primary')).click();
      await page.waitForFunction(r => !r.querySelector('.btn.primary').disabled, row,
        { timeout: key === 'insurance' ? 480000 : 90000, polling: 1000 });
      const max = key === 'consumer' || key === 'insurance' ? 520 : 140;
      const res = (await row.$eval('[data-role=result]', e => e.innerText)).replace(/\s+/g, ' ').slice(0, max);
      console.log('•', key, '|', t, '→', res);
    }
    await page.waitForTimeout(2500);
    await page.screenshot({ path: `${OUT}/tab-${key}.png`, fullPage: true });
    if (key === 'consumer') {
      // The principle animation, mid-way, then the whole tab in dark.
      await page.click('.group[data-group="consumer"] .group-intro [data-a=play]');
      await page.waitForTimeout(9000);
      const intro = await page.$('.group[data-group="consumer"] .group-intro');
      await intro.screenshot({ path: `${OUT}/consumer-principle-light.png` });
      await page.evaluate(() => { document.documentElement.dataset.theme = 'dark'; });
      await page.waitForTimeout(500);
      await page.screenshot({ path: `${OUT}/tab-consumer-dark.png`, fullPage: true });
      await intro.screenshot({ path: `${OUT}/consumer-principle-dark.png` });
      await page.evaluate(() => { document.documentElement.dataset.theme = 'light'; });
    }
    if (key === 'insurance') {
      await page.evaluate(() => { document.documentElement.dataset.theme = 'dark'; });
      await page.waitForTimeout(500);
      await page.screenshot({ path: `${OUT}/tab-insurance-dark.png`, fullPage: true });
      await page.evaluate(() => { document.documentElement.dataset.theme = 'light'; });
    }
  }
  if (!ONLY) {
    await page.click('#navItems button:not(.sub) >> nth=4');
    await page.click('#archAnim [data-a=play]');
    await page.waitForTimeout(3200);
    await page.screenshot({ path: `${OUT}/arch-anim.png` });
  }
  await browser.close();
})();
