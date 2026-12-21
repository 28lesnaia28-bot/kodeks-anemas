import hashlib
import hmac
import json
import os
import time
from datetime import datetime, timezone
from urllib.parse import parse_qsl

import requests
from flask import Blueprint, jsonify, request

game_api = Blueprint("game_api", __name__, url_prefix="/api")

SUPABASE_URL = (os.environ.get("SUPABASE_URL") or "").rstrip("/")
SUPABASE_SERVICE_ROLE_KEY = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "")
BOT_TOKEN = os.environ.get("BOT_TOKEN", "")


class ApiError(Exception):
    def __init__(self, message, status=400):
        self.message = message
        self.status = status


def _verify_init_data(raw):
    """Verify Telegram WebApp initData. Never trust initDataUnsafe from the browser."""
    if not raw or not BOT_TOKEN:
        raise ApiError("Telegram authorization is required", 401)
    values = dict(parse_qsl(raw, keep_blank_values=True))
    received_hash = values.pop("hash", None)
    if not received_hash:
        raise ApiError("Invalid Telegram authorization", 401)
    auth_date = int(values.get("auth_date", "0") or 0)
    if auth_date <= 0 or abs(int(time.time()) - auth_date) > 86400:
        raise ApiError("Telegram authorization expired", 401)
    data_check = "\n".join(f"{k}={v}" for k, v in sorted(values.items()))
    secret = hmac.new(b"WebAppData", BOT_TOKEN.encode(), hashlib.sha256).digest()
    expected = hmac.new(secret, data_check.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected, received_hash):
        raise ApiError("Telegram authorization failed", 401)
    try:
        user = json.loads(values.get("user", "{}"))
        user_id = int(user["id"])
    except (ValueError, KeyError, TypeError, json.JSONDecodeError):
        raise ApiError("Telegram user is missing", 401)
    return user_id


def _user_id():
    return _verify_init_data(request.headers.get("X-Telegram-Init-Data", ""))


def _db(method, table, *, params=None, payload=None, prefer=None):
    if not SUPABASE_URL or not SUPABASE_SERVICE_ROLE_KEY:
        raise ApiError("Game API is not configured on the server", 503)
    headers = {
        "apikey": SUPABASE_SERVICE_ROLE_KEY,
        "Authorization": f"Bearer {SUPABASE_SERVICE_ROLE_KEY}",
        "Content-Type": "application/json",
    }
    if prefer:
        headers["Prefer"] = prefer
    try:
        response = requests.request(
            method, f"{SUPABASE_URL}/rest/v1/{table}",
            params=params, json=payload, headers=headers, timeout=8
        )
    except requests.RequestException:
        raise ApiError("Database temporarily unavailable", 503)
    if response.status_code >= 400:
        # Do not expose Supabase response bodies, which may contain schema details.
        raise ApiError("Database operation failed", 503)
    if not response.content:
        return None
    try:
        return response.json()
    except ValueError:
        return None


@game_api.errorhandler(ApiError)
def _api_error(error):
    return jsonify({"ok": False, "error": error.message}), error.status


@game_api.get("/health")
def health():
    return jsonify({"ok": True, "service": "scriptorium-game-api"})


@game_api.get("/state")
def get_state():
    user_id = _user_id()
    book_id = request.args.get("book_id", "anemas")
    rows = _db("GET", "player_game_state", {
        "user_id": f"eq.{user_id}", "book_id": f"eq.{book_id}", "select": "state,updated_at"
    }) or []
    return jsonify({"ok": True, "state": rows[0]["state"] if rows else {}})


@game_api.put("/state")
def put_state():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    book_id = str(body.get("book_id", "anemas"))[:48]
    state = body.get("state")
    if not isinstance(state, dict) or len(json.dumps(state)) > 24000:
        raise ApiError("Invalid game state")
    _db("POST", "player_game_state", payload={
        "user_id": user_id, "book_id": book_id, "state": state,
        "updated_at": datetime.now(timezone.utc).isoformat()
    }, params={"on_conflict": "user_id,book_id"}, prefer="resolution=merge-duplicates,return=minimal")
    return jsonify({"ok": True})


@game_api.post("/candle/spend")
def spend_candle():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    amount = body.get("amount")
    reason = str(body.get("reason", "action"))[:40]
    if not isinstance(amount, int) or amount < 1 or amount > 10:
        raise ApiError("Invalid candle cost")
    rows = _db("GET", "player_game_state", {
        "user_id": f"eq.{user_id}", "book_id": "eq.anemas", "select": "state"
    }) or []
    state = rows[0]["state"] if rows else {}
    candle = max(0, min(100, int(state.get("candle", 100))))
    if candle < amount:
        raise ApiError("Свеча погасла. Найди масло или новую свечу.", 409)
    state["candle"] = candle - amount
    state["last_candle_reason"] = reason
    state["candle_updated_at"] = datetime.now(timezone.utc).isoformat()
    _db("POST", "player_game_state", payload={
        "user_id": user_id, "book_id": "anemas", "state": state,
        "updated_at": datetime.now(timezone.utc).isoformat()
    }, params={"on_conflict": "user_id,book_id"}, prefer="resolution=merge-duplicates,return=minimal")
    return jsonify({"ok": True, "candle": state["candle"], "dark_clues": state["candle"] == 0})


def _daily_puzzle(user_id):
    today = datetime.now(timezone.utc).date().isoformat()
    attempts = _db("GET", "oracle_attempts", {
        "user_id": f"eq.{user_id}", "puzzle_date": f"eq.{today}", "select": "puzzle_id,is_correct,reward_granted"
    }) or []
    if attempts:
        return today, attempts[0], None
    puzzles = _db("GET", "oracle_puzzles", {
        "active": "eq.true", "select": "id,question", "order": "id.asc"
    }) or []
    if not puzzles:
        raise ApiError("Загадки Оракула ещё не добавлены", 503)
    index = int(hashlib.sha256(f"{user_id}:{today}".encode()).hexdigest(), 16) % len(puzzles)
    return today, None, puzzles[index]


@game_api.get("/oracle")
def oracle_today():
    user_id = _user_id()
    today, attempt, puzzle = _daily_puzzle(user_id)
    if attempt:
        return jsonify({"ok": True, "date": today, "completed": True, "correct": attempt["is_correct"]})
    return jsonify({"ok": True, "date": today, "completed": False,
                    "puzzle": {"id": puzzle["id"], "question": puzzle["question"]}})


@game_api.post("/oracle/answer")
def oracle_answer():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    answer = str(body.get("answer", "")).strip().casefold()
    if not answer or len(answer) > 160:
        raise ApiError("Введи ответ")
    today, attempt, puzzle = _daily_puzzle(user_id)
    if attempt:
        raise ApiError("Сегодня загадка уже решена или попытка использована", 409)
    rows = _db("GET", "oracle_puzzles", {
        "id": f"eq.{puzzle['id']}", "select": "id,answer_hash,reward"
    }) or []
    if not rows:
        raise ApiError("Загадка недоступна", 503)
    expected = rows[0]["answer_hash"]
    actual = hashlib.sha256(answer.encode("utf-8")).hexdigest()
    correct = hmac.compare_digest(actual, expected)
    _db("POST", "oracle_attempts", payload={
        "user_id": user_id, "puzzle_date": today, "puzzle_id": puzzle["id"],
        "is_correct": correct, "reward_granted": False
    }, prefer="return=minimal")
    return jsonify({"ok": True, "correct": correct,
                    "message": "Ответ верен. Награда будет внесена в инвентарь." if correct
                    else "Ответ не совпал. Оракул ждёт тебя завтра."})


@game_api.post("/referrals/qualify")
def qualify_referral():
    user_id = _user_id()
    _db("PATCH", "referrals", params={
        "invitee_id": f"eq.{user_id}", "status": "eq.started"
    }, payload={"status": "qualified", "qualified_at": datetime.now(timezone.utc).isoformat()},
       prefer="return=minimal")
    return jsonify({"ok": True})


@game_api.get("/referrals")
def referral_stats():
    user_id = _user_id()
    rows = _db("GET", "referrals", {
        "referrer_id": f"eq.{user_id}", "select": "status"
    }) or []
    return jsonify({"ok": True, "invited": len(rows),
                    "qualified": sum(r["status"] in ("qualified", "rewarded") for r in rows),
                    "rewarded": sum(r["status"] == "rewarded" for r in rows)})
