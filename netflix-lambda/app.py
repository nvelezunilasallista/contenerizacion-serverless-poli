"""
Netflix Analytics — AWS Lambda Handler
Intermediario entre el frontend y Firestore.
"""

import json
import os
from collections import Counter

import firebase_admin
from firebase_admin import credentials, firestore

# ──────────────────────────────────────────────────────────────
# Firestore singleton (se reutiliza entre invocaciones en caliente)
# ──────────────────────────────────────────────────────────────
_db: firestore.Client | None = None


def get_db() -> tuple[firestore.Client, str]:
    global _db
    if _db is None:
        if not firebase_admin._apps:
            cred_json = os.environ.get("FIREBASE_CREDENTIALS_JSON")
            if cred_json:
                cred_dict = json.loads(cred_json)
                cred = credentials.Certificate(cred_dict)
            else:
                # Fallback: Application Default Credentials (para pruebas locales)
                cred = credentials.ApplicationDefault()
            firebase_admin.initialize_app(cred)
        _db = firestore.client()
    collection_name = os.environ.get("FIRESTORE_COLLECTION", "netflix_users")
    return _db, collection_name


# Campos permitidos para filtros de igualdad
SEARCHABLE_FIELDS = {
    "country",
    "subscription_type",
    "primary_device",
    "favorite_genre",
    "gender",
    "churned",
    "payment_method",
}


# ──────────────────────────────────────────────────────────────
# ENTRY POINT
# ──────────────────────────────────────────────────────────────
def handler(event: dict, context) -> dict:
    # Preflight CORS — Lambda Function URLs usan requestContext.http.method
    # API Gateway usa httpMethod (compatibilidad hacia atrás)
    method = (
        event.get("httpMethod")
        or event.get("requestContext", {}).get("http", {}).get("method", "")
    ).upper()

    if method == "OPTIONS":
        return _response(200, {})

    try:
        raw_body = event.get("body") or "{}"
        body = json.loads(raw_body) if isinstance(raw_body, str) else raw_body

        action: str = body.get("action", "")
        params: dict = body.get("params", {})

        db, collection_name = get_db()
        col = db.collection(collection_name)

        dispatch = {
            "get_user":   _handle_get_user,
            "list_users": _handle_list_users,
            "search":     _handle_search,
            "get_stats":  _handle_get_stats,
        }

        if action not in dispatch:
            return _response(400, {
                "error": f'Acción desconocida: "{action}"',
                "valid_actions": list(dispatch.keys()),
            })

        return dispatch[action](col, params)

    except json.JSONDecodeError:
        return _response(400, {"error": "JSON inválido en el body"})
    except Exception as exc:
        print(f"[ERROR] {type(exc).__name__}: {exc}")
        return _response(500, {"error": "Error interno del servidor", "detail": str(exc)})


# ──────────────────────────────────────────────────────────────
# ACCIONES
# ──────────────────────────────────────────────────────────────

def _handle_get_user(col: firestore.CollectionReference, params: dict) -> dict:
    """Obtiene un único usuario por su user_id (clave principal)."""
    user_id = str(params.get("user_id", "")).strip()
    if not user_id:
        return _response(400, {"error": "El campo user_id es requerido"})

    doc = col.document(user_id).get()
    if not doc.exists:
        return _response(404, {"error": f'Usuario "{user_id}" no encontrado'})

    return _response(200, {"user": doc.to_dict()})


def _handle_list_users(col: firestore.CollectionReference, params: dict) -> dict:
    """
    Lista usuarios con paginación por cursor.
    Acepta filtros de igualdad opcionales.
    Cuando se aplican filtros, la paginación por cursor se desactiva
    (Firestore requiere índices compuestos para filtro + order_by juntos).
    """
    limit = min(int(params.get("limit", 20)), 100)
    filters: dict = params.get("filters", {})
    start_after_id: str = params.get("start_after", "")

    has_filters = any(v for v in filters.values())

    if has_filters:
        # Modo filtrado: sin ordering para no requerir índices compuestos
        query = col
        for field, value in filters.items():
            if field in SEARCHABLE_FIELDS and value:
                query = query.where(field, "==", value)
        query = query.limit(limit)
        docs = list(query.stream())
        users = [d.to_dict() for d in docs]
        return _response(200, {
            "users": users,
            "count": len(users),
            "next_cursor": None,
            "paginated": False,
        })

    else:
        # Modo lista completa: orden por user_id con cursor
        query = col.order_by("user_id")
        if start_after_id:
            last_doc = col.document(start_after_id).get()
            if last_doc.exists:
                query = query.start_after(last_doc)

        query = query.limit(limit)
        docs = list(query.stream())
        users = [d.to_dict() for d in docs]
        next_cursor = docs[-1].id if len(docs) == limit else None

        return _response(200, {
            "users": users,
            "count": len(users),
            "next_cursor": next_cursor,
            "paginated": True,
        })


def _handle_search(col: firestore.CollectionReference, params: dict) -> dict:
    """Búsqueda por un campo específico y su valor."""
    field = str(params.get("field", "")).strip()
    value = str(params.get("value", "")).strip()
    limit = min(int(params.get("limit", 50)), 100)

    if not field or not value:
        return _response(400, {"error": "Los campos field y value son requeridos"})

    if field not in SEARCHABLE_FIELDS:
        return _response(400, {
            "error": f'El campo "{field}" no es buscable',
            "searchable_fields": sorted(SEARCHABLE_FIELDS),
        })

    docs = list(col.where(field, "==", value).limit(limit).stream())
    users = [d.to_dict() for d in docs]

    return _response(200, {
        "users": users,
        "count": len(users),
        "field": field,
        "value": value,
        "limit_reached": len(users) == limit,
    })


CHART_MAP = {
    "subscription": ("by_subscription", "subscription_type", 0),
    "country":      ("by_country",      "country",           15),
    "genre":        ("by_genre",        "favorite_genre",    0),
    "device":       ("by_device",       "primary_device",    0),
}


def _handle_get_stats(col: firestore.CollectionReference, params: dict) -> dict:
    """
    Estadísticas agregadas.
    Acepta parámetro opcional 'chart' para retornar solo los datos de un grafico.
    Sin 'chart': retorna unicamente los KPIs de resumen.
    """
    chart = str(params.get("chart", "")).strip()

    if chart and chart not in CHART_MAP:
        return _response(400, {
            "error": f'Grafico desconocido: "{chart}"',
            "valid_charts": list(CHART_MAP.keys()),
        })

    docs = list(col.stream())
    users = [d.to_dict() for d in docs]

    if not users:
        return _response(200, {"stats": {}})

    total = len(users)
    churned = sum(1 for u in users if u.get("churned") == "Yes")

    def safe_avg(key: str) -> float:
        vals = [float(u[key]) for u in users if u.get(key) is not None]
        return round(sum(vals) / len(vals), 2) if vals else 0.0

    stats = {
        "total_users":            total,
        "churned_users":          churned,
        "churn_rate":             round(churned / total * 100, 2),
        "avg_watch_time_minutes": safe_avg("avg_watch_time_minutes"),
        "avg_rating":             safe_avg("rating_given"),
        "avg_completion_rate":    safe_avg("completion_rate"),
        "avg_sessions_per_week":  safe_avg("watch_sessions_per_week"),
        "avg_monthly_fee":        safe_avg("monthly_fee"),
    }

    if chart:
        key, field, top = CHART_MAP[chart]
        stats[key] = _count(users, field, top)
    else:
        # Carga inicial: retorna todos los graficos en una sola llamada
        for stat_key, field, top in CHART_MAP.values():
            stats[stat_key] = _count(users, field, top)

    return _response(200, {"stats": stats})


# ──────────────────────────────────────────────────────────────
# UTILIDADES
# ──────────────────────────────────────────────────────────────

def _count(users: list[dict], field: str, top: int = 0) -> dict:
    counter = Counter(u.get(field) for u in users if u.get(field))
    items = counter.most_common(top) if top else counter.most_common()
    return dict(items)


def _response(status_code: int, body: dict) -> dict:
    return {
        "statusCode": status_code,
        "headers": {
            "Content-Type": "application/json",
        },
        "body": json.dumps(body, default=str),
    }
