"""Loopback-only driver for party_sheets_test.exs."""

import os
import re
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright


def position(card):
    return card.evaluate(
        """el => el.getBoundingClientRect().top -
                 el.closest('.game-rail').getBoundingClientRect().top"""
    )


def main():
    url = os.environ["TABLE_URL"]
    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        context = browser.new_context(locale="es-ES")
        context.route(
            "**/*",
            lambda route: route.continue_()
            if urlparse(route.request.url).hostname == "localhost"
            else route.abort(),
        )
        desktop = context.new_page()
        home = url.split("/games/")[0] + "/"
        desktop.goto(home + "login")
        desktop.locator("#login-email").fill(os.environ["TEST_EMAIL"])
        desktop.locator("#login-password").fill(os.environ["TEST_PASSWORD"])
        desktop.locator("form[action='/login'] button[type=submit]").click()
        desktop.wait_for_url(home)

        errors, cards = [], []
        for page, suffix, width in [
            (desktop, "", 1440),
            (context.new_page(), "", 375),
            (context.new_page(), "?as=dm", 1440),
        ]:
            page.set_default_timeout(8_000)
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.set_viewport_size({"width": width, "height": 812})
            page.goto(url + suffix)
            expect(page.locator("[data-phx-main]")).to_have_class(re.compile("phx-connected"))
            page.evaluate("document.fonts.ready")
            scope = ".game-rail > .sheet"
            if width == 375:
                page.locator("#sheet-drawer").click()
                page.locator("#mobile-companions > summary").click()
                scope = "#mobile-companions"
            card = page.locator(scope + " [data-character=Lyra]")
            card.locator("summary").press("Enter")
            expect(card.locator(".sheet-resources")).to_be_visible()
            expect(card.locator("[data-resource=arcane-recovery] dd")).to_have_text("Disponible")
            card.evaluate("el => el.scrollIntoView({block: 'start'})")
            cards.append((page, card, position(card)))

        desktop.locator("button[phx-click=resume]").click()
        for page, card, initial in cards:
            expect(card.locator(".action-economy")).to_be_visible()
            expect(card.locator(".sheet-details[open]")).to_have_count(1)
            expect(card.locator(".inventory-list")).to_contain_text("Llave de cobre")
            expect(card.locator("[data-resource=arcane-recovery] dd")).to_have_text("Gastado")
            expect(card.locator(".sheet-xp")).to_contain_text("150 / 300 XP")
            assert abs(position(card) - initial) <= 2, (page.url, initial, position(card))
            assert card.evaluate("el => el.scrollWidth <= el.clientWidth + 1")
            spent = card.locator("[data-resource=arcane-recovery] .sheet-chip")
            expect(spent).to_have_attribute("data-state", "Gastado")
            spent.focus()
            expect(page.locator("#sheet-tooltip")).to_contain_text("Ya gastado")
            expect(page.locator("#sheet-tooltip")).to_be_visible()
            assert page.locator(".game").evaluate("el => el.scrollTop === 0")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert not errors, errors
        browser.close()


if __name__ == "__main__":
    main()
