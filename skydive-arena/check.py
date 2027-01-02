"""Offline navigation smoke test. Run with Python Playwright and installed Chromium."""
from pathlib import Path
import json
import sys
import math
from playwright.sync_api import sync_playwright

def draw_first_arch(page):
    """Replay the level-one guide with actual mouse input on the default seed."""
    canvas = page.locator('#stage canvas')
    box = canvas.bounding_box()
    # Both endpoints are on snow. The crest stays below the fish.
    for step in range(42):
        u = step / 41
        x = 320 + 259 * u
        y = 390 + 19 * u - 67.5 * math.sin(math.pi * u)
        page.mouse.move(box['x'] + box['width'] * x / 1000,
                        box['y'] + box['height'] * y / 560)
        if step == 0:
            page.mouse.down()
    page.mouse.up()
    page.wait_for_selector('#stage canvas[aria-label$=" 3/9"]', timeout=18000)


def check_guide(scope, close):
    scope.locator(".how-steps li").first.wait_for(state="visible")
    steps = scope.locator('.how-steps li').all_text_contents()
    assert len(steps) >= 4
    assert not any('得分' in step or 'score ' in step.lower() for step in steps)
    scope.locator('#guide').click()
    scope.locator(close).wait_for(state='visible')
    scope.locator(close).click()
    scope.locator('#agentGuide').click()
    prompt = scope.locator('#prompt').input_value()
    assert all(step in prompt for step in steps), steps
    scope.locator('#copy').wait_for(state='visible')
    scope.locator(close).click()


def check_records(page):
    page.click('[href="#stop"]')
    page.click('#btnRecords')
    assert page.locator('#exportSummaries').count() == 0
    assert page.get_by_role('dialog', name='Local records').is_visible()
    page.click('#close')
    page.click('#guide')
    assert page.get_by_role('dialog', name='Rules & scoring').is_visible()
    page.click('#close')
    legacy = dict(id='stop', name='Previous', role='human', plan='Single · L1',
                  date='2026-01-01T00:00:00Z', score=640)
    page.evaluate("""old => localStorage.setItem('lca.2.history', JSON.stringify([
        {...old, events: ['omit']}, ...Array(149).fill({...old, id: 'studio'})
    ]))""", legacy)
    page.click('#choose')
    page.click('#role [data-value=agent]')
    page.click('#mode [data-value=single]')
    page.click('#level [data-value="3"]')
    page.click('#seedMode [data-value=custom]')
    page.fill('#seed', 'compare-03')
    page.click('#save')
    page.click('#start')
    page.keyboard.press('Space')
    with page.expect_download() as log:
        page.click('#download')
    assert log.value.suggested_filename == 'SkyDive-Arena-stop-agent.json'
    report = json.loads(log.value.path().read_text(encoding='utf-8'))
    assert report['events']
    page.click('#btnRecords')
    assert page.locator('#settings .metric').count() == 2
    with page.expect_download() as saved:
        page.click('#exportSummaries')
    assert saved.value.suggested_filename == 'SkyDive-Arena-stop-summaries.json'
    data = json.loads(saved.value.path().read_text(encoding='utf-8'))
    assert data['id'] == 'stop'
    latest, previous = data['summaries']
    assert latest['role'] == 'agent' and latest['score'] == report['score']
    assert latest['version'] == report['version'] and latest['roundCount'] == 1
    assert latest['seed'] == 'compare-03' and latest['mode'] == 'single'
    assert latest['lang'] == 'en' and latest['edition'] == 'classic'
    assert latest['initialLevel'] == latest['level'] == 3
    assert previous['name'] == legacy['name'] and previous['score'] == legacy['score']
    assert previous['seed'] is None and previous['initialLevel'] is None
    assert all('events' not in row for row in data['summaries'])
    assert page.evaluate("JSON.parse(localStorage.getItem('lca.2.history')).length") == 150


def check(page, path):
    errors = []
    page.on('pageerror', lambda exc: errors.append(str(exc)))
    page.on('requestfailed', lambda req: errors.append(req.url[:120]))
    page.on('websocket', lambda ws: errors.append(ws.url))
    page.on('request', lambda r: errors.append(r.url[:120]) if r.url.startswith(('http:', 'https:')) else None)
    page.set_default_timeout(8000)
    page.goto(path.resolve().as_uri())
    assert page.locator('.tile').count() == 13
    tile = page.locator('.tile').first
    embedded = tile.get_attribute('href') == '#cups'
    tile.click()
    cups = page.frame_locator('#cupGame') if embedded else page
    check_guide(cups, '#guideClose')
    cups.locator('#btnSettings').click()
    assert cups.locator('#lvTable tr[data-l]').count() == 9
    cups.locator('#btnCloseSettings').click()
    cups.locator('#btnLang2').click()
    check_guide(cups, '#guideClose')
    cups.locator('#btnStart').click()
    cups.locator('#lobby').wait_for(state='hidden')
    cups.locator('#btnQuit').wait_for(state='visible')
    assert cups.locator('#btnQuit').inner_text() == 'Quit'
    # An opaque lobby can cover a running game while the HUD still passes visibility checks.
    cups.locator('#stage.picking .cup').first.click(timeout=18000)
    cups.locator('#caption[data-p="good"], #caption[data-p="bad"]').wait_for()
    cups.locator('#hudRound').filter(has_text='2 / 10').wait_for()
    cups.locator('#btnBack').click()
    page.wait_for_selector('.tile')
    for locale in ['en', 'zh']:
        assert page.locator('html').get_attribute('lang').startswith(locale)
        for game in ['penguin', 'that', 'chorus', 'foley', 'stop', 'studio', 'courier', 'festival', 'duet', 'desk', 'mask', 'robot']:
            page.click('[href="#'+game+'"]')
            page.wait_for_selector(".how-steps")
            assert page.locator('#backHome').is_visible(), game
            assert not page.locator('#gear').is_visible(), game
            page.click('#choose')
            assert page.get_by_label('Name (optional)' if locale == 'en' else '名称（可选）').count() == 1
            page.click('#seedMode [data-value=custom]')
            assert page.get_by_label('Seed value' if locale == 'en' else '种子值', exact=True).is_visible()
            page.click('#seedMode [data-value=official]')
            assert not page.locator('#seedLabel').is_visible()
            assert page.locator('#settings .lvtable [data-level]').count() == 5
            if game in ('that','chorus','foley','courier','festival','duet','desk'):
                assert page.locator('#edition .on').get_attribute('data-value') == 'advanced'
                advanced = page.locator('.lvtable').inner_text()
                page.click('#edition [data-value=classic]')
                assert page.locator('.lvtable').inner_text() != advanced
                page.click('#edition [data-value=advanced]')
            page.click('#save')
            assert page.locator('#start').bounding_box()['y'] < 710, game
            check_guide(page, '#close')
            page.click('#start')
            page.wait_for_selector('#stage > :not(style)', state='attached')
            if game == 'robot':
                page.wait_for_function("() => /^1:[0-4]/.test(document.querySelector('.rb-clock')?.textContent)", timeout=20000)
                assert not page.locator('.rb-guide').is_visible()
                assert page.locator('.rb-gl').is_visible()
                assert page.locator('.result').count() == 0
                page.keyboard.press('Space')
                page.locator('.rb-grip').filter(has_text='闭合' if locale == 'zh' else 'Closed').wait_for()
            if game == 'mask':
                field = page.locator('#stage canvas')
                field.hover()
                page.mouse.down()
                page.mouse.move(550, 365, steps=4)
                page.mouse.up()
            if game == 'desk':
                page.frame_locator('#dd-sheet').locator('canvas').first.wait_for(state='visible', timeout=10000)
                page.wait_for_selector('.dd-wave.talk')
                assert page.locator('#dd-send').is_disabled()
            if game == 'penguin' and locale == 'zh':
                draw_first_arch(page)
            if game in ['duet', 'foley']:
                assert not page.locator('.dt-play,.fl .btn').count()
            page.wait_for_timeout(140)
            assert page.locator('#stage').evaluate('(s) => s.scrollWidth <= 1010 && s.scrollHeight <= 570'), game
            page.click('#exit')
            page.click('#backHome')
            page.wait_for_selector('.tile')
        page.click('#lang')
    check_records(page)
    assert not errors, errors
    print('OK',path)

if __name__ == '__main__':
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=['--enable-unsafe-swiftshader'])
        for path in map(Path, sys.argv[1:] or [Path(__file__).with_name('index.html')]):
            check(browser.new_page(offline=True, viewport=dict(width=1366, height=768)), path)
        browser.close()
