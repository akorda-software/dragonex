"""Loopback-only checks for the sheet tooltip and the real PlayerDraft hook."""

import os
import re
from pathlib import Path
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright


URL = os.environ["TABLE_URL"]
ARTIFACTS = os.environ.get("DRAGONEX_BROWSER_ARTIFACTS")


def capture(page, name):
    if ARTIFACTS:
        path = Path(ARTIFACTS) / f"chips-{name}.png"
        path.parent.mkdir(parents=True, exist_ok=True)
        page.screenshot(path=path, animations="disabled")


def connected(page):
    expect(page.locator("[data-phx-main]")).to_have_class(re.compile("phx-connected"))
    page.evaluate("document.fonts.ready")


def tooltip(page, chip, text):
    tip = page.locator("#sheet-tooltip")
    expect(tip).to_be_visible()
    expect(tip).to_contain_text(text)
    expect(chip).to_have_attribute("aria-describedby", "sheet-tooltip")
    assert tip.evaluate(
        """el => {
          const r = el.getBoundingClientRect();
          return r.top >= 0 && r.left >= 0 && r.bottom <= innerHeight && r.right <= innerWidth &&
            el.scrollHeight <= el.clientHeight + 1 && el.scrollWidth <= el.clientWidth + 1 &&
            getComputedStyle(el).pointerEvents === "none";
        }"""
    )
    return tip


def draft(page, text):
    field = page.locator("#player-input-text")
    expect(field).to_have_value(text)
    expect(field).to_be_focused()
    expect(page.locator("#player-input button[type=submit]")).to_be_enabled()
    assert field.evaluate(
        """el => el.selectionStart === el.value.length && el.selectionEnd === el.value.length &&
          el.value === sessionStorage.getItem(el.form.dataset.draftKey)"""
    )


def desktop(page):
    own = page.locator(".game-rail-left .card.mine")
    spent = own.locator("[data-resource=breath-weapon] button")
    expect(spent).to_be_disabled()
    spent.focus()
    tooltip(page, spent, "2d6")
    page.keyboard.press("Enter")
    expect(page.locator("#player-input-text")).to_have_value("")
    page.keyboard.press("Tab")
    tooltip(page, own.locator(".sheet-weapons button"), "Cuerpo a cuerpo")
    page.locator("#player-input-text").focus()
    expect(page.locator("#sheet-tooltip")).to_be_hidden()
    missile = own.locator(".sheet-chip").filter(has_text="Proyectil mágico")
    missile.hover()
    tip = tooltip(page, missile, "3d4+3")
    expect(tip).to_contain_text("Automático")
    capture(page, "desktop-hover")
    page.keyboard.press("Escape")
    expect(tip).to_be_hidden()
    missile.focus()
    tooltip(page, missile, "Añadir al borrador")
    page.locator(".game-rail-left").evaluate("el => el.scrollTop += el.scrollTop ? -20 : 20")
    expect(tip).to_be_hidden()
    page.locator("#player-input-text").fill("Me cubro.   ")
    missile.click()
    draft(page, "Me cubro. Lanzo Proyectil mágico sobre ")
    capture(page, "desktop-insert")
    page.reload()
    connected(page)
    expect(page.locator("#player-input-text")).to_have_value("Me cubro. Lanzo Proyectil mágico sobre ")
    page.locator("#player-input-text").fill("")
    expect(page.locator("#player-input button[type=submit]")).to_be_disabled()
    own.locator(".sheet-weapons button").press("Enter")
    draft(page, "Ataco con Bastón a ")
    page.locator("#player-input-text").fill("")
    own.locator("[data-resource=arcane-recovery] button").click()
    draft(page, "Uso Recuperación arcana")
    companion = page.locator(".game-rail-right > .sheet [data-character=Thane]")
    companion.locator("summary").click()
    spent = companion.locator("[data-resource=second-wind] .sheet-chip")
    spent.hover()
    tooltip(page, spent, "Ya gastado")
    capture(page, "companion")
    spent.click()
    expect(page.locator("#player-input-text")).to_have_value("Uso Recuperación arcana")
    expect(companion.locator("[data-insert]")).to_have_count(0)
    page.mouse.move(0, 0)
    expect(tip).to_be_hidden()


def mobile(page):
    drawer = page.locator("#sheet-drawer")
    drawer.tap()
    own = page.locator("#player-sheets .card.mine")
    potion = own.locator(".sheet-chip").filter(has_text="Poción de curación")
    potion.hover()
    tooltip(page, potion, "2d4+2 PG")
    capture(page, "mobile-hover")
    potion.tap()
    expect(drawer).to_have_attribute("aria-expanded", "false")
    draft(page, "Bebo mi Poción de curación")
    capture(page, "mobile-insert")
    drawer.tap()
    own.locator(".sheet-chip").filter(has_text="Escudo").tap()
    expect(drawer).to_have_attribute("aria-expanded", "false")
    draft(page, "Bebo mi Poción de curación Lanzo Escudo")


def main():
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        for width, check in [(1440, desktop), (375, mobile)]:
            phone = width == 375
            context = browser.new_context(
                locale="es-ES", viewport={"width": width, "height": 812},
                has_touch=phone, is_mobile=phone, reduced_motion="reduce" if phone else "no-preference",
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
            home = URL.split("/games/")[0] + "/"
            page.goto(home + "login")
            page.locator("#login-email").fill(os.environ["TEST_EMAIL"])
            page.locator("#login-password").fill(os.environ["TEST_PASSWORD"])
            page.locator("form[action='/login'] button[type=submit]").click()
            page.wait_for_url(home)
            page.goto(URL)
            connected(page)
            try:
                check(page)
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            except Exception:
                capture(page, f"failure-{width}")
                raise
            context.close()
        assert not errors, errors
        browser.close()


if __name__ == "__main__":
    main()
