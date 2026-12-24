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
    values.pop("signature", None)
    if not received_hash:
        raise ApiError("Invalid Telegram authorization", 401)
    try:
        auth_date = int(values.get("auth_date", "0") or 0)
    except ValueError:
        raise ApiError("Invalid Telegram authorization", 401)
    now = int(time.time())
    if auth_date <= 0 or now - auth_date > 86400 or auth_date > now + 60:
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



def _rpc(name, payload):
    if not SUPABASE_URL or not SUPABASE_SERVICE_ROLE_KEY:
        raise ApiError("Game API is not configured on the server", 503)
    headers = {
        "apikey": SUPABASE_SERVICE_ROLE_KEY,
        "Authorization": f"Bearer {SUPABASE_SERVICE_ROLE_KEY}",
        "Content-Type": "application/json",
    }
    try:
        response = requests.post(
            f"{SUPABASE_URL}/rest/v1/rpc/{name}",
            json=payload, headers=headers, timeout=8
        )
    except requests.RequestException:
        raise ApiError("Database temporarily unavailable", 503)
    if response.status_code >= 400:
        raise ApiError("Database operation failed", 503)
    try:
        return response.json()
    except ValueError:
        return {}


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



@game_api.get("/progress")
def get_progress():
    user_id = _user_id()
    book_id = request.args.get("book_id", "anemas")
    if book_id not in {"anemas", "pechat"}:
        raise ApiError("Неизвестная книга.")
    rows = _db("GET", "player_progress", {
        "user_id": f"eq.{user_id}", "book_id": "eq.{book_id}",
        "select": "scene,clues,branches_done,updated_at"
    }) or []
    if not rows:
        return jsonify({"ok": True, "progress": None})
    row = rows[0]
    return jsonify({"ok": True, "progress": {
        "scene": row.get("scene") or ("p2_prologue" if book_id == "pechat" else "s0_prologue"),
        "clues": row.get("clues") or [],
        "branchesDone": row.get("branches_done") or {},
        "updatedAt": int(datetime.fromisoformat(row["updated_at"].replace("Z","+00:00")).timestamp()*1000)
            if row.get("updated_at") else 0
    }})


@game_api.put("/progress")
def put_progress():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    book_id = str(body.get("book_id", "anemas"))
    if book_id not in {"anemas", "pechat"}:
        raise ApiError("Неизвестная книга.")
    default_scene = "p2_prologue" if book_id == "pechat" else "s0_prologue"
    scene = body.get("scene", default_scene)
    if not isinstance(scene, str) or not scene or len(scene) > 80:
        raise ApiError("Некорректная сцена.")
    clues = body.get("clues", [])
    allowed_clues = {
        # Глава I · Кодекс Анемас
        "Воск на изломе и надрезанное звено цепи",
        "Печать с императорским вензелем",
        "Подделка: слишком свежий пергамент",
        "След тяжёлой перчатки",
        "Записка с шифром на латыни и греческом",
        "Слова сторожа у Золотых ворот",
        # Глава II · Печать Палеолога
        "Фрагмент воска с двойным оттиском",
        "Обрывок латинского счёта с восковой крошкой",
        "След массивного перстня с геммой",
        "Черновик хрисовула с подчищенной датой",
        "Царапины на внутреннем запоре ларца",
        "Запись о выдаче казённого воска",
    }
    if not isinstance(clues, list) or len(clues) > 6 or any(c not in allowed_clues for c in clues):
        raise ApiError("Некорректный архив улик.")
    branches = body.get("branchesDone", {})
    allowed_branches = {"khartsmen", "grigory", "soranzo", "gate", "arseniy", "genoa", "keeper", "chancery"}
    if not isinstance(branches, dict) or set(branches) - (allowed_branches | {"_deductionErrors", "_redHerrings", "_resumeScene"}):
        raise ApiError("Некорректные отметки расследования.")
    if any(type(branches.get(k, False)) is not bool for k in allowed_branches):
        raise ApiError("Некорректные отметки расследования.")
    if "_deductionErrors" in branches and (type(branches["_deductionErrors"]) is not int or branches["_deductionErrors"] < 0):
        raise ApiError("Некорректный счётчик дедукции.")
    if "_redHerrings" in branches and (
        not isinstance(branches["_redHerrings"], list)
        or len(branches["_redHerrings"]) > 8
        or any(not isinstance(item, str) or len(item) > 180 for item in branches["_redHerrings"])
    ):
        raise ApiError("Некорректный список ложных следов.")
    if "_resumeScene" in branches and (
        not isinstance(branches["_resumeScene"], str) or not branches["_resumeScene"] or len(branches["_resumeScene"]) > 80
    ):
        raise ApiError("Некорректная точка продолжения.")
    updated_at = datetime.now(timezone.utc).isoformat()
    _db("POST", "player_progress", payload={
        "user_id": user_id, "book_id": book_id, "scene": scene,
        "clues": clues, "branches_done": branches, "updated_at": updated_at
    }, params={"on_conflict": "user_id,book_id"},
       prefer="resolution=merge-duplicates,return=minimal")
    return jsonify({"ok": True, "updated_at": updated_at})


@game_api.get("/state")
def get_state():
    user_id = _user_id()
    book_id = request.args.get("book_id", "anemas")
    rows = _db("GET", "player_game_state", {
        "user_id": f"eq.{user_id}", "book_id": f"eq.{book_id}", "select": "state,updated_at"
    }) or []
    return jsonify({"ok": True, "state": rows[0]["state"] if rows else {}})


@game_api.post("/candle/spend")
def spend_candle():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    amount = body.get("amount")
    reason = str(body.get("reason", "action"))[:40]
    if not isinstance(amount, int) or amount < 1 or amount > 10:
        raise ApiError("Invalid candle cost")
    result = _rpc("scriptorium_spend_candle", {
        "p_user_id": user_id, "p_amount": amount, "p_reason": reason
    })
    if not result.get("ok"):
        raise ApiError("Свеча погасла. Найди масло или новую свечу.", 409)
    return jsonify(result)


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
    actual = hashlib.sha256(answer.encode("utf-8")).hexdigest()
    result = _rpc("scriptorium_answer_oracle", {
        "p_user_id": user_id, "p_puzzle_date": today,
        "p_puzzle_id": puzzle["id"], "p_answer_hash": actual
    })
    if result.get("already_used"):
        raise ApiError("Сегодня загадка уже решена или попытка использована", 409)
    result["message"] = "Ответ верен. Свеча пополнена на 20%." if result.get("correct") else "Ответ не совпал. Оракул ждёт тебя завтра."
    return jsonify(result)



@game_api.post("/referrals/qualify")
def qualify_referral():
    user_id = _user_id()
    progress = _db("GET", "player_progress", {
        "user_id": f"eq.{user_id}", "book_id": "eq.anemas", "select": "scene"
    }) or []
    if not progress or progress[0].get("scene") in ("", "shelf", "s0_prologue"):
        raise ApiError("Сначала начни расследование", 409)
    result = _rpc("scriptorium_qualify_referral", {"p_invitee_id": user_id})
    return jsonify(result)


@game_api.get("/referrals")
def referral_stats():
    user_id = _user_id()
    rows = _db("GET", "referrals", {
        "referrer_id": f"eq.{user_id}", "select": "status"
    }) or []
    return jsonify({"ok": True, "invited": len(rows),
                    "qualified": sum(r["status"] in ("qualified", "rewarded") for r in rows),
                    "rewarded": sum(r["status"] == "rewarded" for r in rows)})


@game_api.post("/deduction/link")
def deduction_link():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    clue_a = str(body.get("clue_a", "")).upper()
    clue_b = str(body.get("clue_b", "")).upper()
    allowed = {"WAX", "SEAL", "FAKE", "GLOVE", "CIPHER", "WITNESS"}
    if clue_a not in allowed or clue_b not in allowed or clue_a == clue_b:
        raise ApiError("Выбери две разные улики из архива.")
    result = _rpc("scriptorium_link_clues", {
        "p_user_id": user_id, "p_clue_a": clue_a, "p_clue_b": clue_b
    })
    return jsonify(result)


@game_api.get("/cipher")
def cipher_list():
    _user_id()
    rows = _db("GET", "cipher_puzzles", {
        "active": "eq.true",
        "select": "id,title,ciphertext,alphabet",
        "order": "id.asc"
    }) or []
    return jsonify({"ok": True, "puzzles": rows})


@game_api.post("/cipher/solve")
def cipher_solve():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    puzzle_id = str(body.get("puzzle_id", ""))[:48]
    answer = str(body.get("answer", "")).strip().casefold()
    shift = body.get("shift")
    if not puzzle_id or not answer or len(answer) > 160:
        raise ApiError("Введи расшифрованную фразу.")
    if not isinstance(shift, int) or shift < 1 or shift > 25:
        raise ApiError("Выбери сдвиг от 1 до 25.")
    result = _rpc("scriptorium_solve_cipher", {
        "p_user_id": user_id,
        "p_puzzle_id": puzzle_id,
        "p_answer_hash": hashlib.sha256(answer.encode("utf-8")).hexdigest(),
        "p_shift": shift
    })
    return jsonify(result)


@game_api.post("/npc/interrogate")
def npc_interrogate():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    npc_id = str(body.get("npc_id", ""))[:48]
    tone = str(body.get("tone", ""))
    if npc_id not in {"khartsmen", "grigory", "soranzo"}:
        raise ApiError("Неизвестный собеседник.")
    if tone not in {"pressure", "bribe", "scripture"}:
        raise ApiError("Выбери способ допроса.")
    result = _rpc("scriptorium_interrogate", {
        "p_user_id": user_id, "p_npc_id": npc_id, "p_tone": tone
    })
    # The hidden type and correct tone are never returned by the API.
    return jsonify(result)



@game_api.post("/factions/choice")
def faction_choice():
    user_id = _user_id()
    body = request.get_json(silent=True) or {}
    choice_id = str(body.get("choice_id", ""))[:48]
    if choice_id not in {"khartsmen_pressure", "grigory_trust", "soranzo_trust"}:
        raise ApiError("Неизвестный выбор.")
    result = _rpc("scriptorium_apply_faction_choice", {
        "p_user_id": user_id, "p_choice_id": choice_id
    })
    return jsonify(result)


@game_api.post("/seals/truth-ink")
def use_truth_ink():
    user_id = _user_id()
    result = _rpc("scriptorium_use_truth_ink", {"p_user_id": user_id})
    if not result.get("ok"):
        raise ApiError(result.get("message", "Печать недоступна."), 409)
    return jsonify(result)


@game_api.post("/ending/resolve")
def resolve_ending():
    user_id = _user_id()
    progress = _db("GET", "player_progress", {
        "user_id": f"eq.{user_id}", "book_id": "eq.anemas", "select": "scene"
    }) or []
    if not progress or progress[0].get("scene") != "e_epilogue":
        raise ApiError("Сначала дойди до эпилога расследования.", 409)
    result = _rpc("scriptorium_resolve_ending", {"p_user_id": user_id})
    return jsonify(result)


@game_api.post("/book/reset")
def reset_book():
    user_id = _user_id()
    result = _rpc("scriptorium_reset_book", {"p_user_id": user_id})
    return jsonify(result)
