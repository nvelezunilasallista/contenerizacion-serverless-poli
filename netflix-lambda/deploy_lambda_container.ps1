# ── CONFIGURACION ────────────────────────────────────────────
$AWS_REGION           = "us-east-1"
$AWS_ACCOUNT_ID       = "751360575543"
$ECR_REPO_NAME        = "netflix-analytics-lambda"
$LAMBDA_NAME          = "netflix-analytics"
$ROLE_NAME            = "netflix-analytics-lambda-role"
$FIRESTORE_COLLECTION = "csv_imports"
$IMAGE_TAG            = "latest"
$CRED_FILE            = "firebase_credentials.json"   # JSON de cuenta de servicio Firebase
# ─────────────────────────────────────────────────────────────

$IMAGE_URI = "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/${ECR_REPO_NAME}:${IMAGE_TAG}"

# Helper: convierte objeto PS a JSON y lo graba sin BOM
# Usa forward slashes para compatibilidad con AWS CLI en Windows
function Save-Json($filePath, $object) {
    $json      = $object | ConvertTo-Json -Depth 10 -Compress
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($filePath, $json, $utf8NoBom)
    return "file://" + $filePath.Replace("\", "/")
}

Write-Host "============================================="
Write-Host " DESPLIEGUE LAMBDA NETFLIX ANALYTICS"
Write-Host "============================================="

# =============================================================
Write-Host ""
Write-Host "== PASO 1: Leer credenciales Firebase =="
if (-not (Test-Path $CRED_FILE)) {
    Write-Host "ERROR: No se encontro el archivo '$CRED_FILE'."
    Write-Host "Crea o copia el JSON de cuenta de servicio de Firebase en:"
    Write-Host "  $((Get-Location).Path)\$CRED_FILE"
    exit 1
}
$FIREBASE_CREDENTIALS_JSON = (Get-Content $CRED_FILE -Raw).Trim()
Write-Host "Credenciales Firebase cargadas desde: $CRED_FILE"

# =============================================================
Write-Host ""
Write-Host "== PASO 2: Crear rol IAM =="
aws iam get-role --role-name $ROLE_NAME 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creando rol $ROLE_NAME ..."

    $trustObj = [ordered]@{
        Version   = "2012-10-17"
        Statement = @(
            [ordered]@{
                Effect    = "Allow"
                Principal = [ordered]@{ Service = "lambda.amazonaws.com" }
                Action    = "sts:AssumeRole"
            }
        )
    }

    $trustRef = Save-Json "$env:TEMP\trust_policy.json" $trustObj
    Write-Host "Trust policy generada en: $trustRef"

    aws iam create-role --role-name $ROLE_NAME --assume-role-policy-document $trustRef | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR al crear el rol. Abortando."; exit 1 }

    aws iam attach-role-policy `
        --role-name $ROLE_NAME `
        --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

    Remove-Item "$env:TEMP\trust_policy.json" -ErrorAction SilentlyContinue

    Write-Host "Rol creado. Esperando 15 segundos para propagacion en AWS..."
    Start-Sleep -Seconds 15
} else {
    Write-Host "El rol ya existe: $ROLE_NAME"
}

$LAMBDA_ROLE_ARN = "arn:aws:iam::${AWS_ACCOUNT_ID}:role/$ROLE_NAME"
Write-Host "ARN del rol: $LAMBDA_ROLE_ARN"

# =============================================================
Write-Host ""
Write-Host "== PASO 3: Crear repositorio ECR =="
aws ecr describe-repositories --repository-names $ECR_REPO_NAME --region $AWS_REGION 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    aws ecr create-repository --repository-name $ECR_REPO_NAME --region $AWS_REGION | Out-Null
    Write-Host "Repositorio ECR creado: $ECR_REPO_NAME"
} else {
    Write-Host "Repositorio ECR ya existe: $ECR_REPO_NAME"
}

# =============================================================
Write-Host ""
Write-Host "== PASO 4: Login en ECR =="
aws ecr get-login-password --region $AWS_REGION | `
    docker login --username AWS --password-stdin "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"

# =============================================================
Write-Host ""
Write-Host "== PASO 5: Build, Tag y Push de la imagen Docker =="
$env:DOCKER_BUILDKIT = "0"
docker build --platform linux/amd64 -t "${ECR_REPO_NAME}:${IMAGE_TAG}" .
docker tag "${ECR_REPO_NAME}:${IMAGE_TAG}" $IMAGE_URI
docker push $IMAGE_URI

# =============================================================
Write-Host ""
Write-Host "== PASO 6: Crear o actualizar la Lambda =="
# Guardar variables de entorno en archivo JSON temporal (evita problemas con caracteres especiales)
$envObj = [ordered]@{
    Variables = [ordered]@{
        FIRESTORE_COLLECTION        = $FIRESTORE_COLLECTION
        FIREBASE_CREDENTIALS_JSON   = $FIREBASE_CREDENTIALS_JSON
    }
}
$envRef = Save-Json "$env:TEMP\lambda_env.json" $envObj
Write-Host "Variables de entorno guardadas en: $envRef"

$functionJson = aws lambda get-function --function-name $LAMBDA_NAME --region $AWS_REGION 2>$null
$functionExists = $LASTEXITCODE -eq 0
$functionInfo = if ($functionExists) { $functionJson | ConvertFrom-Json } else { $null }

if (-not $functionExists) {
    Write-Host "Creando funcion Lambda..."
    aws lambda create-function `
        --function-name $LAMBDA_NAME `
        --package-type Image `
        --code ImageUri=$IMAGE_URI `
        --role $LAMBDA_ROLE_ARN `
        --region $AWS_REGION `
        --timeout 30 `
        --memory-size 256 `
        --environment $envRef
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR al crear la Lambda. Abortando."; exit 1 }
    Write-Host "Lambda creada."

} elseif ($functionExists -and $functionInfo.Configuration.PackageType -eq "Zip") {
    Write-Host "La funcion existe como ZIP. Eliminando para recrear como Image..."
    aws lambda delete-function --function-name $LAMBDA_NAME --region $AWS_REGION
    Start-Sleep -Seconds 5
    aws lambda create-function `
        --function-name $LAMBDA_NAME `
        --package-type Image `
        --code ImageUri=$IMAGE_URI `
        --role $LAMBDA_ROLE_ARN `
        --region $AWS_REGION `
        --timeout 30 `
        --memory-size 256 `
        --environment $envRef
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR al crear la Lambda. Abortando."; exit 1 }
    Write-Host "Lambda recreada como Image."

} else {
    Write-Host "La funcion ya existe como Image, actualizando imagen y variables..."
    aws lambda update-function-code `
        --function-name $LAMBDA_NAME `
        --image-uri $IMAGE_URI `
        --region $AWS_REGION | Out-Null

    Write-Host "Esperando que el codigo se actualice..."
    aws lambda wait function-updated --function-name $LAMBDA_NAME --region $AWS_REGION

    aws lambda update-function-configuration `
        --function-name $LAMBDA_NAME `
        --region $AWS_REGION `
        --timeout 30 `
        --memory-size 256 `
        --environment $envRef | Out-Null
    Write-Host "Lambda actualizada."
}

Remove-Item "$env:TEMP\lambda_env.json" -ErrorAction SilentlyContinue

Write-Host "Esperando a que la Lambda este lista..."
aws lambda wait function-exists --function-name $LAMBDA_NAME --region $AWS_REGION
aws lambda wait function-active --function-name $LAMBDA_NAME --region $AWS_REGION

# =============================================================
Write-Host ""
Write-Host "== PASO 7: Configurar Function URL (CORS) =="

$corsObj = [ordered]@{
    AllowOrigins  = @("*")
    AllowMethods  = @("*")
    AllowHeaders  = @("Content-Type", "Authorization")
    MaxAge        = 86400
}
$corsRef = Save-Json "$env:TEMP\lambda_cors.json" $corsObj

$existingUrlJson = aws lambda get-function-url-config `
    --function-name $LAMBDA_NAME `
    --region $AWS_REGION 2>$null
$urlExists = $LASTEXITCODE -eq 0

if (-not $urlExists) {
    Write-Host "Creando Function URL..."
    $urlConfig = aws lambda create-function-url-config `
        --function-name $LAMBDA_NAME `
        --auth-type NONE `
        --cors $corsRef `
        --region $AWS_REGION | ConvertFrom-Json
    $FUNCTION_URL = $urlConfig.FunctionUrl
    Write-Host "Function URL creada."
} else {
    Write-Host "Function URL ya existe, actualizando CORS..."
    aws lambda update-function-url-config `
        --function-name $LAMBDA_NAME `
        --cors $corsRef `
        --region $AWS_REGION | Out-Null
    $FUNCTION_URL = ($existingUrlJson | ConvertFrom-Json).FunctionUrl
    Write-Host "CORS actualizado."
}

Remove-Item "$env:TEMP\lambda_cors.json" -ErrorAction SilentlyContinue

# =============================================================
Write-Host ""
Write-Host "== PASO 8: Permiso de invocacion publica =="
aws lambda remove-permission --function-name $LAMBDA_NAME `
    --statement-id allow-public-url --region $AWS_REGION 2>$null | Out-Null

aws lambda add-permission `
    --function-name $LAMBDA_NAME `
    --statement-id allow-public-url `
    --action lambda:InvokeFunctionUrl `
    --principal "*" `
    --function-url-auth-type NONE `
    --region $AWS_REGION | Out-Null

Write-Host "Permiso de invocacion publica configurado."

# =============================================================
Write-Host ""
Write-Host "============================================="
Write-Host " DESPLIEGUE COMPLETADO"
Write-Host "============================================="
Write-Host " Lambda      : $LAMBDA_NAME"
Write-Host " Imagen      : $IMAGE_URI"
Write-Host " Rol IAM     : $LAMBDA_ROLE_ARN"
Write-Host " Coleccion   : $FIRESTORE_COLLECTION"
Write-Host " Function URL: $FUNCTION_URL"
Write-Host "============================================="
Write-Host ""
Write-Host "Para probar la lambda:"
Write-Host "  curl -X POST $FUNCTION_URL \`"
Write-Host "    -H 'Content-Type: application/json' \`"
Write-Host "    -d '{\"action\":\"get_stats\",\"params\":{}}'"
