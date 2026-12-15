"""Live journal, condition tooltips, draft targets and feedback on loopback."""

import os
import sys
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright

from sheet_chips import URL, capture, connected, draft, tooltip


def layout(page):
    bad = page.evaluate(
        """() => {
          const nodes = [document.documentElement, ...document.querySelectorAll(
            '.game,.game-body,.game-center,.game-rail,.scene-strip,.scene-body,.scene-present,' +
            '.scene-journal,.combatant,.ct-name,.conds,.cond-badge,.game-input-area,#quick-actions'
          )];
          return nodes.filter(n => n.clientWidth && n.scrollWidth > n.clientWidth + 1)
            .map(n => [n.className || n.tagName, n.scrollWidth, n.clientWidth]);
        }"""
    )
    assert not bad, (page.viewport_size, bad)
    assert page.locator("#scene-strip summary").bounding_box()["height"] <= 48
    assert page.locator("#quick-actions").bounding_box()["height"] <= 46
    expect(page.locator("#player-input")).to_be_in_viewport(ratio=0.99)


def small_screens(page):
    # A short screen must keep the declaration field usable while reading clues.
    strip = page.locator("#scene-strip")
    for width, height in [(375, 667), (640, 360)]:
        page.set_viewport_size({"width": width, "height": height})
        page.wait_for_function("([w,h]) => innerWidth === w && innerHeight === h", arg=[width, height])
        layout(page)
        strip.locator("summary").tap()
        expect(strip).to_have_attribute("open", "")
        layout(page)
        strip.evaluate("el => el.scrollTop = el.scrollHeight")
        expect(strip.locator("summary")).to_be_in_viewport(ratio=0.95)
        expect(strip.locator(".scene-facts li").last).to_be_in_viewport()
        strip.locator("summary").tap()
        expect(strip).not_to_have_attribute("open", "")
        expect(page.locator("#log")).to_be_visible()


def insert(page, button, text, phone):
    page.locator("#player-input-text").fill("")
    expect(page.locator("#player-input button[type=submit]")).to_be_disabled()
    button.tap() if phone else button.click()
    draft(page, text)


def exploration(page, phone, device):
    strip = page.locator("#scene-strip")
    strip.locator("summary").click()
    expect(strip.locator(".scene-count")).to_have_text("2 pistas")
    expect(strip.locator(".scene-clock")).to_have_text("1 h 10 min")
    expect(strip.locator(".scene-facts li")).to_have_count(2)
    expect(strip.locator(".scene-absent")).to_contain_text("Leo")
    layout(page)
    capture(page, "journal-" + device)
    insert(page, strip.locator("button[data-insert=Mira]"), "Mira", phone)
    quick = page.locator("#quick-actions button")
    short = quick.filter(has_text="Descanso corto")
    short.hover()
    tooltip(page, short, "dados de golpe")
    capture(page, "rests-" + device)
    insert(page, short, "Hacemos un descanso corto", phone)
    insert(page, quick.filter(has_text="Descanso largo"), "Hacemos un descanso largo", phone)
    page.locator("#player-input-text").fill("")
    # Observe even very brief classes during a fast sequence of committed tools.
    page.evaluate(
        """() => {
          window.feedback = new Set();
          new MutationObserver(changes => {
            for (const {target, oldValue} of changes) {
              const name = target.dataset.character;
              if (!name) continue;
              for (const cls of ['is-damaged', 'is-healed', 'is-updated']) {
                if (target.classList.contains(cls) || oldValue?.split(' ').includes(cls))
                  window.feedback.add(name + ':' + cls);
              }
            }
          }).observe(document.querySelector('#game-table'), {
            attributes:true, attributeOldValue:true, attributeFilter:['class'], subtree:true
          });
        }"""
    )


def after_commits(page, phone, device):
    strip = page.locator("#scene-strip[open]")
    expect(strip.locator(".scene-count")).to_have_text("3 pistas")
    expect(strip.locator(".scene-facts li").first).to_contain_text("hilera de huellas")
    expect(strip.locator(".scene-absent")).to_contain_text("Mira")
    expect(strip.locator("button[data-insert=Mira]")).to_have_count(0)
    expect(page.locator("#quick-actions")).to_contain_text("Esquivar")
    expect(page.locator('[data-character=Lyra][data-hp="5"]').first).to_be_attached()
    expect(page.locator('[data-character=Thane][data-hp="5"]').first).to_be_attached()
    expect(page.locator("[data-character=Vex] .inventory-list").first).to_contain_text("Llave de cobre")
    changes = set(page.evaluate("Array.from(window.feedback)"))
    if phone:
        assert not changes, changes  # reduced motion
    else:
        assert changes == {"Lyra:is-healed", "Thane:is-damaged", "Vex:is-updated"}, changes
    expect(page.locator(".is-updated, .is-healed, .is-damaged")).to_have_count(0)
    page.mouse.move(0, 0)
    page.keyboard.press("Escape")
    close = page.locator("#dice-tray-close, #dice-close")
    if close.is_visible():
        close.click()
        expect(close).to_be_hidden()
    layout(page)
    capture(page, "updated-" + device)


def combat(page, phone, device):
    drawer = page.locator("#sheet-drawer")
    if phone:
        drawer.tap()
    tracker = page.locator(".mobile-combat-tracker" if phone else ".game-rail-left")
    badge = tracker.locator("[data-combatant=Thane] [data-condition=blessed]")
    badge.hover()
    tip = tooltip(page, badge, "Concentración · Bendición · 48 s")
    expect(tip).to_contain_text("Origen · Lyra")
    expect(tip).to_contain_text("1d4")
    capture(page, "condition-" + device)
    page.keyboard.press("Escape")
    expect(tip).to_be_hidden()
    expect(tracker.locator("[data-insert=Thane], [data-insert=Vex]")).to_have_count(0)
    expect(tracker.locator("button[data-insert=Lyra]")).to_have_count(1)
    weapon = page.locator(".combat-player-sheet .sheet-weapons button").filter(has_text="Espada larga")
    insert(page, weapon, "Ataco con Espada larga a ", phone)
    if phone:
        expect(drawer).to_have_attribute("aria-expanded", "false")
        page.locator(".initiative button[data-insert=goblin]").tap()
    else:
        tracker.locator("[data-combatant=goblin]").click()
    draft(page, "Ataco con Espada larga a goblin")
    layout(page)
    capture(page, "target-" + device)
    quick = page.locator("#quick-actions button")
    dodge = quick.filter(has_text="Esquivar")
    dodge.focus()
    help_box = tooltip(page, dodge, "desventaja").bounding_box()
    assert help_box["y"] + help_box["height"] <= dodge.bounding_box()["y"]
    capture(page, "dodge-" + device)
    insert(page, dodge, "Esquivo los ataques", phone)
    aid = quick.filter(has_text="Estabilizar")
    insert(page, aid, "Intento estabilizar a Vex", phone)
    capture(page, "aid-" + device)
    if phone:
        small_screens(page)


def main(stage):
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        pages = []
        try:
            for width, device in [(1440, "desktop"), (375, "mobile")]:
                phone = device == "mobile"
                context = browser.new_context(
                    locale="es-ES", viewport={"width": width, "height": 812 if phone else 900},
                    has_touch=phone, is_mobile=phone,
                    reduced_motion="reduce" if phone else "no-preference",
                )
                context.route(
                    "**/*",
                    lambda route: route.continue_()
                    if urlparse(route.request.url).hostname == "localhost"
                    else route.abort(),
                )
                page = context.new_page()
                page.set_default_timeout(6_000)
                page.on("pageerror", lambda error: errors.append(str(error)))
                pages.append((page, phone, device))
                home = URL.split("/games/")[0] + "/"
                page.goto(home + "login")
                page.locator("#login-email").fill(os.environ["TEST_EMAIL"])
                page.locator("#login-password").fill(os.environ["TEST_PASSWORD"])
                page.locator("form[action='/login'] button[type=submit]").click()
                page.wait_for_url(home)
                page.goto(URL)
                connected(page)
                if stage == "combat":
                    combat(page, phone, device)
                else:
                    exploration(page, phone, device)
            if stage == "exploration":
                pages[0][0].locator("button[phx-click=resume]").click()
                for args in pages:
                    after_commits(*args)
            assert not errors, errors
        except Exception:
            for page, _, device in pages:
                capture(page, f"failure-{stage}-{device}")
            raise
        finally:
            browser.close()


if __name__ == "__main__":
    main(sys.argv[1])
