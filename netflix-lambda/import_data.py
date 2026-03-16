"""
import_data.py — Importa el CSV de Netflix a Firestore

Uso:
    pip install firebase-admin
    python import_data.py netflix_user_behavior_dataset.csv [collection] [ruta/credenciales.json]

Ejemplo:
    python import_data.py netflix_user_behavior_dataset.csv netflix_users ./serviceAccount.json
"""

import csv
import json
import sys
from pathlib import Path

import firebase_admin
from firebase_admin import credentials, firestore


def _parse_row(row: dict) -> dict:
    """Convierte las strings del CSV a sus tipos nativos."""
    return {
        "user_id":                    row["user_id"],
        "age":                        int(row["age"]),
        "gender":                     row["gender"],
        "country":                    row["country"],
        "account_age_months":         int(row["account_age_months"]),
        "subscription_type":          row["subscription_type"],
        "monthly_fee":                float(row["monthly_fee"]),
        "payment_method":             row["payment_method"],
        "primary_device":             row["primary_device"],
        "devices_used":               int(row["devices_used"]),
        "favorite_genre":             row["favorite_genre"],
        "avg_watch_time_minutes":     int(row["avg_watch_time_minutes"]),
        "watch_sessions_per_week":    int(row["watch_sessions_per_week"]),
        "binge_watch_sessions":       int(row["binge_watch_sessions"]),
        "completion_rate":            int(row["completion_rate"]),
        "rating_given":               float(row["rating_given"]),
        "content_interactions":       int(row["content_interactions"]),
        "recommendation_click_rate":  int(row["recommendation_click_rate"]),
        "days_since_last_login":      int(row["days_since_last_login"]),
        "churned":                    row["churned"],
    }


def import_to_firestore(csv_path: str, collection: str, cred_path: str | None) -> None:
    # Inicializar Firebase
    if not firebase_admin._apps:
        if cred_path:
            cred = credentials.Certificate(cred_path)
        else:
            cred = credentials.ApplicationDefault()
        firebase_admin.initialize_app(cred)

    db = firestore.client()
    col = db.collection(collection)

    # Leer CSV
    with open(csv_path, encoding="utf-8") as f:
        rows = list(csv.DictReader(f))

    total = len(rows)
    BATCH_SIZE = 500  # Máximo soportado por Firestore
    batches_done = 0

    print(f"\n  Importando {total:,} registros a colección '{collection}'...")
    print(f"  Usando batches de {BATCH_SIZE} documentos\n")

    for start in range(0, total, BATCH_SIZE):
        batch = db.batch()
        chunk = rows[start : start + BATCH_SIZE]

        for row in chunk:
            doc_data = _parse_row(row)
            ref = col.document(doc_data["user_id"])
            batch.set(ref, doc_data)

        batch.commit()
        batches_done += 1
        end = min(start + BATCH_SIZE, total)
        pct = int(end / total * 100)
        bar = "#" * (pct // 5) + "-" * (20 - pct // 5)
        print(f"  [{bar}] {pct:3d}%  —  {end:,}/{total:,} registros", end="\r")

    print(f"\n\n  Importacion completa. {total:,} documentos en '{collection}'.\n")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)

    csv_file   = sys.argv[1]
    coll_name  = sys.argv[2] if len(sys.argv) > 2 else "netflix_users"
    cred_file  = sys.argv[3] if len(sys.argv) > 3 else None

    if not Path(csv_file).exists():
        print(f"  ERROR: No se encontro el archivo '{csv_file}'")
        sys.exit(1)

    import_to_firestore(csv_file, coll_name, cred_file)
