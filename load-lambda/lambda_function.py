"""
AWS Lambda: S3 CSV -> Firestore (batch upload) -> S3 move
Trigger: S3 ObjectCreated en carpeta 'incoming/'
"""

import csv
import io
import os
import logging
import boto3
import firebase_admin
from firebase_admin import credentials, firestore

# ── Logging ──────────────────────────────────────────────────────────────────
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# ── Configuración (ajusta con variables de entorno o directamente aquí) ───────
FIRESTORE_COLLECTION = os.environ.get("FIRESTORE_COLLECTION", "netflix_dataset")
DEST_FOLDER          = os.environ.get("DEST_FOLDER", "processed/")   # carpeta destino en S3
BATCH_SIZE           = int(os.environ.get("BATCH_SIZE", "400"))       # máx 500 en Firestore

# ── Inicialización Firebase (una sola vez por contenedor Lambda) ──────────────
if not firebase_admin._apps:
    # El archivo de credenciales va dentro del mismo zip de la Lambda
    cred_path = os.path.join(os.path.dirname(__file__), "firebase_credentials.json")
    cred = credentials.Certificate(cred_path)
    firebase_admin.initialize_app(cred)

db = firestore.client()

# ── Cliente S3 ────────────────────────────────────────────────────────────────
s3 = boto3.client("s3")


# ─────────────────────────────────────────────────────────────────────────────
def lambda_handler(event, context):
    """Punto de entrada de la Lambda."""
    processed_files = []

    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        key    = record["s3"]["object"]["key"]

        logger.info(f"Procesando archivo: s3://{bucket}/{key}")

        try:
            rows_inserted = process_file(bucket, key)
            move_file(bucket, key)
            processed_files.append({"file": key, "rows": rows_inserted, "status": "ok"})
            logger.info(f"OK {key} -> {rows_inserted} registros insertados, movido a '{DEST_FOLDER}'")

        except Exception as exc:
            logger.error(f"ERROR procesando {key}: {exc}", exc_info=True)
            processed_files.append({"file": key, "status": "error", "error": str(exc)})

    return {"statusCode": 200, "body": processed_files}


# ─────────────────────────────────────────────────────────────────────────────
def process_file(bucket: str, key: str) -> int:
    """Lee el CSV de S3 e inserta los registros en Firestore por lotes."""

    # 1. Descargar el CSV desde S3
    response = s3.get_object(Bucket=bucket, Key=key)
    raw_content = response["Body"].read().decode("utf-8-sig")  # utf-8-sig elimina BOM si existe

    # 2. Parsear CSV
    reader = csv.DictReader(io.StringIO(raw_content))
    rows = list(reader)

    if not rows:
        logger.warning(f"El archivo {key} está vacío o solo tiene encabezados.")
        return 0

    logger.info(f"Filas a insertar: {len(rows)}")

    # 3. Insertar en Firestore por lotes
    total_inserted = 0
    batch = db.batch()
    count_in_batch = 0

    for row in rows:
        # Limpia valores vacíos (opcional, mejora la calidad del documento)
        clean_row = {k: (v if v != "" else None) for k, v in row.items()}

        doc_ref = db.collection(FIRESTORE_COLLECTION).document()
        batch.set(doc_ref, clean_row)
        count_in_batch += 1
        total_inserted += 1

        # Commit cuando se alcanza el límite del lote
        if count_in_batch >= BATCH_SIZE:
            batch.commit()
            logger.info(f"  Lote commiteado: {total_inserted} registros hasta ahora")
            batch = db.batch()
            count_in_batch = 0

    # Commit del último lote parcial
    if count_in_batch > 0:
        batch.commit()
        logger.info(f"  Último lote commiteado: {count_in_batch} registros")

    return total_inserted


# ─────────────────────────────────────────────────────────────────────────────
def move_file(bucket: str, source_key: str):
    """Copia el archivo a la carpeta de procesados y elimina el original."""
    filename = source_key.split("/")[-1]
    dest_key = f"{DEST_FOLDER.rstrip('/')}/{filename}"

    # Copiar
    s3.copy_object(
        Bucket=bucket,
        CopySource={"Bucket": bucket, "Key": source_key},
        Key=dest_key,
    )
    logger.info(f"Archivo copiado a: s3://{bucket}/{dest_key}")

    # Eliminar original
    s3.delete_object(Bucket=bucket, Key=source_key)
    logger.info(f"Archivo original eliminado: s3://{bucket}/{source_key}")
