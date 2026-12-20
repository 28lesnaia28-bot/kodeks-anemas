import os
import requests
from flask import Flask, request

TOKEN = (os.environ.get("BOT_TOKEN") or "").strip()
DEFAULT_WEBAPP = "https://28lesnaia28-bot.github.io/kodeks-anemas/"
WEBAPP_URL = (os.environ.get("WEBAPP_URL") or "").strip() or DEFAULT_WEBAPP
RENDER_URL = (os.environ.get("RENDER_EXTERNAL_URL") or "").strip()

app = Flask(__name__)

def tg_api(method, payload):
    url = f"https://api.telegram.org/bot{TOKEN}/{method}"
    try:
        r = requests.post(url, json=payload, timeout=20)
        print(f"TG {method} -> {r.status_code}: {r.text}", flush=True)
        return r
    except Exception as e:
        print(f"TG {method} EXCEPTION: {e}", flush=True)
        return None

@app.route("/")
def health():
    return "Bot is running"

@app.route("/webhook", methods=["POST"])
def webhook():
    data = request.get_json(force=True, silent=True) or {}
    print("UPDATE:", data, flush=True)
    message = data.get("message") or data.get("edited_message")
    if message and "text" in message and message["text"].startswith("/start"):
        chat_id = message["chat"]["id"]
        name = message["from"].get("first_name", "исследователь")
        text = (
            f"Здравствуй, {name}.\n\n"
            "Это «Скрипторий» — архив интерактивных исторических детективов.\n"
            "Первая книга: «Кодекс Анемас». Константинополь, ночь перед штурмом 1453 года."
        )
        keyboard = {
            "inline_keyboard": [[
                {
                    "text": "▶ Играть",
                    "web_app": {"url": WEBAPP_URL}
                }
            ]]
        }
        tg_api("sendMessage", {
            "chat_id": chat_id,
            "text": text,
            "reply_markup": keyboard
        })
    return "OK", 200

if __name__ == "__main__":
    print(f"Starting. RENDER_URL={RENDER_URL}, WEBAPP_URL={WEBAPP_URL}, TOKEN_SET={bool(TOKEN)}", flush=True)
    if TOKEN and RENDER_URL:
        tg_api("setWebhook", {"url": f"{RENDER_URL}/webhook"})
    port = int(os.environ.get("PORT", 10000))
    app.run(host="0.0.0.0", port=port)
