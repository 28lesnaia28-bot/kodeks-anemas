import os
import re
import requests
from flask import Flask, request

TOKEN = (os.environ.get("BOT_TOKEN") or "").strip()
DEFAULT_WEBAPP = "https://28lesnaia28-bot.github.io/kodeks-anemas/"
WEBAPP_URL = (os.environ.get("WEBAPP_URL") or "").strip() or DEFAULT_WEBAPP
RENDER_URL = (os.environ.get("RENDER_EXTERNAL_URL") or "").strip()
WEBHOOK_SECRET = (os.environ.get("TELEGRAM_WEBHOOK_SECRET") or "").strip()

app = Flask(__name__)
from game_api import game_api
app.register_blueprint(game_api)


def tg_api(method, payload):
    if not TOKEN:
        return None
    url = f"https://api.telegram.org/bot{TOKEN}/{method}"
    try:
        response = requests.post(url, json=payload, timeout=20)
        print(f"TG {method} -> {response.status_code}", flush=True)
        return response
    except requests.RequestException as exc:
        print(f"TG {method} EXCEPTION: {exc}", flush=True)
        return None


@app.route("/")
def health():
    return "Bot is running"


@app.route("/webhook", methods=["POST"])
def webhook():
    if WEBHOOK_SECRET and request.headers.get("X-Telegram-Bot-Api-Secret-Token") != WEBHOOK_SECRET:
        return "Forbidden", 403
    data = request.get_json(force=True, silent=True) or {}
    message = data.get("message") or data.get("edited_message")
    if message and isinstance(message.get("text"), str) and message["text"].startswith("/start"):
        chat_id = message["chat"]["id"]
        sender = message.get("from") or {}
        name = sender.get("first_name", "исследователь")
        parts = message["text"].split(maxsplit=1)
        referral = parts[1].strip() if len(parts) > 1 else ""
        if re.fullmatch(r"ref_\d{1,20}", referral):
            # Registration of the referral is performed by the authenticated game API
            # after the invitee opens the Mini App; no reward is granted from a bot command.
            webapp_url = f"{WEBAPP_URL}?startapp={referral}"
        else:
            webapp_url = WEBAPP_URL
        greeting = (
            f"Здравствуй, {name}.\n\n"
            "Это «Скрипторий» — архив интерактивных исторических детективов.\n"
            "Первая книга: «Кодекс Анемас». Константинополь, ночь перед штурмом 1453 года."
        )
        keyboard = {"inline_keyboard": [[{"text": "▶ Играть", "web_app": {"url": webapp_url}}]]}
        tg_api("sendMessage", {"chat_id": chat_id, "text": greeting, "reply_markup": keyboard})
    return "OK", 200


if __name__ == "__main__":
    print(f"Starting. RENDER_URL={RENDER_URL}, WEBAPP_URL={WEBAPP_URL}, TOKEN_SET={bool(TOKEN)}", flush=True)
    if TOKEN and RENDER_URL:
        payload = {"url": f"{RENDER_URL}/webhook"}
        if WEBHOOK_SECRET:
            payload["secret_token"] = WEBHOOK_SECRET
        tg_api("setWebhook", payload)
    port = int(os.environ.get("PORT", 10000))
    app.run(host="0.0.0.0", port=port)
