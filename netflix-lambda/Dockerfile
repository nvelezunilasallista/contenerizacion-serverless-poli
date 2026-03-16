FROM --platform=linux/amd64 public.ecr.aws/lambda/python:3.11


COPY requirements.txt ${LAMBDA_TASK_ROOT}/

RUN pip install --no-cache-dir \
    -r ${LAMBDA_TASK_ROOT}/requirements.txt \
    --target ${LAMBDA_TASK_ROOT}

# Copiar el handler
COPY app.py ${LAMBDA_TASK_ROOT}/

# Punto de entrada: módulo.función
CMD ["app.handler"]
