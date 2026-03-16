# Netflix Dataset — Plataforma de Análisis

Proyecto integrador desarrollado para la asignatura de **Contenerización de Aplicaciones** del **Politécnico Grancolombiano**.

## Autores

| Nombre |
|---|
| Néstor Vélez Vargas |
| Juan Zamorano Zapata |

---

## Descripción general

Sistema completo de ingesta, almacenamiento y visualización de datos de comportamiento de usuarios de Netflix. La arquitectura conecta tres componentes independientes desplegados en AWS y Firebase:

```
CSV → S3 (incoming/) ──► load-lambda ──► Firestore ◄── netflix-lambda ◄── netflix-dashboard
```

---

## Componentes

### 1. `netflix-dashboard` — Dashboard Web

Interfaz de usuario interactiva construida con HTML5, CSS3 y JavaScript vanilla. Permite explorar los datos de usuarios de Netflix a través de tres vistas:

- **Indicadores**: KPIs agregados (total de usuarios, tasa de churn, tiempo de visualización promedio, calificaciones, etc.).
- **Gráficas**: Visualizaciones de distribución por tipo de suscripción, países, géneros favoritos y dispositivos, renderizadas con Chart.js.
- **Buscar**: Explorador de usuarios con búsqueda por ID, filtros por campo (país, dispositivo, género, etc.) y listado paginado.

Se comunica directamente con `netflix-lambda` a través de una AWS Lambda Function URL.

---

### 2. `netflix-lambda` — API Backend

Función AWS Lambda contenerizada (Python 3.11) que actúa como capa de acceso a datos entre el dashboard y Firestore. Expone cuatro acciones principales:

| Acción | Descripción |
|---|---|
| `get_user` | Obtiene un usuario por su ID |
| `list_users` | Lista usuarios con paginación basada en cursor |
| `search` | Filtra usuarios por igualdad de campo |
| `get_stats` | Calcula estadísticas agregadas y datos para gráficas |

Desplegada como imagen Docker en AWS ECR. Incluye script PowerShell para automatizar el despliegue.

---

### 3. `load-lambda` — Pipeline de Ingesta

Función AWS Lambda contenerizada (Python 3.11) que implementa un pipeline ETL event-driven. Se dispara automáticamente cuando se sube un archivo CSV a la carpeta `incoming/` de un bucket S3, procesa las filas en lotes y las inserta en Firestore. Una vez procesado, el archivo es movido a la carpeta `processed/` para su archivo.

Configuración disponible mediante variables de entorno:

| Variable | Descripción |
|---|---|
| `FIRESTORE_COLLECTION` | Colección destino en Firestore |
| `DEST_FOLDER` | Carpeta de archivos procesados en S3 |
| `BATCH_SIZE` | Tamaño de lote para escritura (máx. 500) |

---

## Fuente de datos

El dataset utilizado es el **Netflix User Behavior Dataset**, obtenido de [Kaggle](https://www.kaggle.com/). Contiene registros de comportamiento de usuarios de Netflix incluyendo tipo de suscripción, dispositivo, país, género favorito, tiempo de visualización y más.

---

## Tecnologías utilizadas

- **Frontend**: HTML5, CSS3, JavaScript, Chart.js, Feather Icons
- **Backend**: Python 3.11, Firebase Admin SDK, boto3
- **Infraestructura**: AWS Lambda, AWS S3, AWS ECR, Google Firestore
- **Contenerización**: Docker
