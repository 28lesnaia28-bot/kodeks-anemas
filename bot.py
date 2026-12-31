import os
import re
import hmac
import requests
from datetime import datetime, timezone
from flask import Flask, request

TOKEN = (os.environ.get("BOT_TOKEN") or "").strip()
DEFAULT_WEBAPP = "https://28lesnaia28-bot.github.io/kodeks-anemas/"
WEBAPP_URL = (os.environ.get("WEBAPP_URL") or "").strip() or DEFAULT_WEBAPP
RENDER_URL = (os.environ.get("RENDER_EXTERNAL_URL") or "").strip()
WEBHOOK_SECRET = (os.environ.get("TELEGRAM_WEBHOOK_SECRET") or "").strip()
SUPABASE_URL = (os.environ.get("SUPABASE_URL") or "https://pohvdmrkyiqtbhqjipl.supabase.co").rstrip("/")
SUPABASE_SERVICE_ROLE_KEY = (os.environ.get("SUPABASE_SERVICE_ROLE_KEY") or "").strip()

app = Flask(__name__)
from game_api import game_api
app.register_blueprint(game_api)

ALLOWED_WEB_ORIGINS = {"https://28lesnaia28-bot.github.io"}


@app.after_request
def add_game_api_cors(response):
    origin = request.headers.get("Origin", "")
    if origin in ALLOWED_WEB_ORIGINS and request.path.startswith("/api/"):
        response.headers["Access-Control-Allow-Origin"] = origin
        response.headers["Vary"] = "Origin"
        response.headers["Access-Control-Allow-Headers"] = "Content-Type, X-Telegram-Init-Data"
        response.headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, OPTIONS"
        response.headers["Access-Control-Max-Age"] = "600"
    return response



def register_referral(invitee_id, referrer_id):
    if not SUPABASE_SERVICE_ROLE_KEY or not invitee_id or invitee_id == referrer_id:
        return
    try:
        requests.post(
            f"{SUPABASE_URL}/rest/v1/referrals",
            params={"on_conflict": "invitee_id"},
            json={"invitee_id": invitee_id, "referrer_id": referrer_id, "status": "started"},
            headers={
                "apikey": SUPABASE_SERVICE_ROLE_KEY,
                "Authorization": f"Bearer {SUPABASE_SERVICE_ROLE_KEY}",
                "Content-Type": "application/json",
                "Prefer": "resolution=ignore-duplicates,return=minimal",
            },
            timeout=8,
        )
    except requests.RequestException as exc:
        print(f"Referral registration failed: {exc}", flush=True)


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

def supabase_headers():
    return {
        "apikey": SUPABASE_SERVICE_ROLE_KEY,
        "Authorization": f"Bearer {SUPABASE_SERVICE_ROLE_KEY}",
        "Content-Type": "application/json",
        "Prefer": "resolution=merge-duplicates,return=minimal",
    }


def touch_notification_user(user_id):
    if not SUPABASE_SERVICE_ROLE_KEY or not user_id:
        return
    try:
        requests.post(
            f"{SUPABASE_URL}/rest/v1/radmivali_notification_preferences",
            params={"on_conflict": "telegram_user_id"},
            json={"telegram_user_id": int(user_id), "last_start_at": datetime.now(timezone.utc).isoformat()},
            headers=supabase_headers(),
            timeout=8,
        )
    except requests.RequestException as exc:
        print(f"Notification preference touch failed: {exc}", flush=True)


def notification_consent(user_id):
    if not SUPABASE_SERVICE_ROLE_KEY or not user_id:
        return False
    try:
        response = requests.get(
            f"{SUPABASE_URL}/rest/v1/radmivali_notification_preferences",
            params={"select": "consent", "telegram_user_id": f"eq.{int(user_id)}", "limit": "1"},
            headers=supabase_headers(),
            timeout=8,
        )
        if response.ok:
            rows = response.json() or []
            return bool(rows and rows[0].get("consent"))
        print(f"Notification preference read failed: {response.status_code}", flush=True)
    except (requests.RequestException, ValueError) as exc:
        print(f"Notification preference read exception: {exc}", flush=True)
    return False


def save_notification_consent(user_id, enabled):
    if not SUPABASE_SERVICE_ROLE_KEY or not user_id:
        return False
    now = datetime.now(timezone.utc).isoformat()
    row = {
        "telegram_user_id": int(user_id),
        "consent": bool(enabled),
        "updated_at": now,
        "opted_out_at": None if enabled else now,
    }
    if enabled:
        row["consent_source"] = "explicit_button"
        row["consented_at"] = now
    try:
        response = requests.post(
            f"{SUPABASE_URL}/rest/v1/radmivali_notification_preferences",
            params={"on_conflict": "telegram_user_id"},
            json=row,
            headers=supabase_headers(),
            timeout=8,
        )
        if not response.ok:
            print(f"Notification preference save failed: {response.status_code} {response.text[:300]}", flush=True)
        return response.ok
    except requests.RequestException as exc:
        print(f"Notification preference save exception: {exc}", flush=True)
        return False


def notification_keyboard(consented):
    news_button = {
        "text": "🔕 Отключить новости" if consented else "🔔 Получать новости",
        "callback_data": "news_optout" if consented else "news_optin",
    }
    return {"inline_keyboard": [
        [{"text": "▶ Играть", "web_app": {"url": WEBAPP_URL}}],
        [news_button],
    ]}


@app.route("/")
def health():
    return "Bot is running"


@app.route("/internal/radmivali/notification-send", methods=["POST"])
def radmivali_notification_relay_send():
    configured_secret = (os.environ.get("RADMIVALI_CONTROL_RELAY_SECRET") or "").strip()
    supplied_secret = request.headers.get("X-Radmivali-Relay-Secret", "")
    if not configured_secret or not hmac.compare_digest(supplied_secret, configured_secret):
        return {"error": "unauthorized"}, 401

    body = request.get_json(silent=True) or {}
    try:
        user_id = int(body.get("telegram_user_id") or 0)
    except (TypeError, ValueError):
        user_id = 0
    title = body.get("title")
    message_text = body.get("message")
    if user_id <= 0 or not isinstance(title, str) or not title.strip() or len(title.strip()) > 160:
        return {"error": "invalid_recipient_or_title"}, 400
    if not isinstance(message_text, str) or not message_text.strip() or len(message_text.strip()) > 3500:
        return {"error": "invalid_message"}, 400

    # Recheck opt-in in the game's own database immediately before sending.
    if not notification_consent(user_id):
        return {"ok": True, "status": "skipped", "reason": "consent_not_enabled"}, 200

    result = tg_api("sendMessage", {
        "chat_id": user_id,
        "text": title.strip() + "\\n\\n" + message_text.strip(),
        "disable_web_page_preview": True,
    })
    if not result:
        return {"ok": False, "status": "failed", "error": "telegram_unavailable"}, 502
    try:
        data = result.json()
    except ValueError:
        data = {}
    if not result.ok or not data.get("ok"):
        return {"ok": False, "status": "failed", "error": "telegram_delivery_failed"}, 502
    return {
        "ok": True,
        "status": "sent",
        "telegram_message_id": (data.get("result") or {}).get("message_id"),
    }, 200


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
            referrer_id = int(referral[4:])
            register_referral(int(sender.get("id", 0)), referrer_id)
        webapp_url = WEBAPP_URL
        user_id = int(sender.get("id") or 0)
        touch_notification_user(user_id)
        consented = notification_consent(user_id)
        greeting = (
            f"Здравствуй, {name}.\n\n"
            "Это «Скрипторий» — архив интерактивных исторических детективов.\n"
            "Первая книга: «Кодекс Анемас». Константинополь, ночь перед штурмом 1453 года."
        )
        if consented:
            greeting += "\n\n🔔 Вы подписаны на редкие сообщения о важных обновлениях проекта. Отписаться можно кнопкой ниже."
        else:
            greeting += "\n\nХотите получать редкие сообщения о новых главах и важных обновлениях? Подписка необязательна."
        tg_api("sendMessage", {"chat_id": chat_id, "text": greeting, "reply_markup": notification_keyboard(consented)})
    callback = data.get("callback_query")
    if callback:
        callback_id = callback.get("id")
        sender = callback.get("from") or {}
        user_id = int(sender.get("id") or 0)
        action = callback.get("data") or ""
        message_data = callback.get("message") or {}
        chat_id = (message_data.get("chat") or {}).get("id")
        message_id = message_data.get("message_id")
        if action == "news_optin":
            saved = save_notification_consent(user_id, True)
            tg_api("answerCallbackQuery", {"callback_query_id": callback_id, "text": "Подписка включена" if saved else "Не удалось сохранить настройку. Попробуйте позже.", "show_alert": not saved})
            if saved and chat_id and message_id:
                tg_api("editMessageReplyMarkup", {"chat_id": chat_id, "message_id": message_id, "reply_markup": notification_keyboard(True)})
        elif action == "news_optout":
            saved = save_notification_consent(user_id, False)
            tg_api("answerCallbackQuery", {"callback_query_id": callback_id, "text": "Вы отписались от новостей" if saved else "Не удалось сохранить настройку. Попробуйте позже.", "show_alert": not saved})
            if saved and chat_id and message_id:
                tg_api("editMessageReplyMarkup", {"chat_id": chat_id, "message_id": message_id, "reply_markup": notification_keyboard(False)})
        elif action == "news_later":
            tg_api("answerCallbackQuery", {"callback_query_id": callback_id, "text": "Хорошо, подписка не включена"})
        return "OK", 200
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
