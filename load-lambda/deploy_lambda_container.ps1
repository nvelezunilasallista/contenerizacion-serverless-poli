# ── CONFIGURACION ────────────────────────────────────────────
$AWS_REGION       = "us-east-1"
$AWS_ACCOUNT_ID   = "751360575543"
$ECR_REPO_NAME    = "lambda-s3-firestore"
$LAMBDA_NAME      = "s3-csv-to-firestore"
$ROLE_NAME        = "lambda-s3-firestore-role"
$S3_BUCKET        = "mi-bucket-csv-firestore"  
$INCOMING_FOLDER  = "incoming/"
$PROCESSED_FOLDER = "processed/"
$IMAGE_TAG        = "latest"
# ─────────────────────────────────────────────────────────────

$IMAGE_URI  = "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/${ECR_REPO_NAME}:${IMAGE_TAG}"
$LAMBDA_ARN = "arn:aws:lambda:${AWS_REGION}:${AWS_ACCOUNT_ID}:function:$LAMBDA_NAME"

# Helper: convierte objeto PS a JSON y lo graba sin BOM
# Usa forward slashes para compatibilidad con AWS CLI en Windows
function Save-Json($filePath, $object) {
    $json      = $object | ConvertTo-Json -Depth 10 -Compress
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($filePath, $json, $utf8NoBom)
    # Retorna la ruta con forward slashes para AWS CLI
    return "file://" + $filePath.Replace("\", "/")
}

Write-Host "============================================="
Write-Host " DESPLIEGUE LAMBDA S3 -> FIRESTORE"
Write-Host "============================================="

# =============================================================
Write-Host ""
Write-Host "== PASO 1: Crear bucket S3 =="
aws s3api head-bucket --bucket $S3_BUCKET --region $AWS_REGION 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creando bucket $S3_BUCKET ..."
    if ($AWS_REGION -eq "us-east-1") {
        aws s3api create-bucket --bucket $S3_BUCKET --region $AWS_REGION | Out-Null
    } else {
        aws s3api create-bucket --bucket $S3_BUCKET --region $AWS_REGION `
            --create-bucket-configuration LocationConstraint=$AWS_REGION | Out-Null
    }
    aws s3api put-public-access-block --bucket $S3_BUCKET `
        --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
    Write-Host "Bucket creado: $S3_BUCKET"
} else {
    Write-Host "El bucket ya existe: $S3_BUCKET"
}
Write-Host "Creando carpetas..."
aws s3api put-object --bucket $S3_BUCKET --key $INCOMING_FOLDER  | Out-Null
aws s3api put-object --bucket $S3_BUCKET --key $PROCESSED_FOLDER | Out-Null
Write-Host "Carpetas creadas."

# =============================================================
Write-Host ""
Write-Host "== PASO 2: Crear rol IAM =="
aws iam get-role --role-name $ROLE_NAME 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creando rol $ROLE_NAME ..."

    # Trust policy como objeto PS -> ConvertTo-Json genera JSON perfecto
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

    $s3Obj = [ordered]@{
        Version   = "2012-10-17"
        Statement = @(
            [ordered]@{
                Effect   = "Allow"
                Action   = @("s3:GetObject","s3:PutObject","s3:DeleteObject","s3:CopyObject")
                Resource = "arn:aws:s3:::${S3_BUCKET}/*"
            }
        )
    }

    $trustRef = Save-Json "$env:TEMP\trust_policy.json" $trustObj
    $s3Ref    = Save-Json "$env:TEMP\s3_policy.json"    $s3Obj

    Write-Host "Trust policy generada en: $trustRef"

    aws iam create-role --role-name $ROLE_NAME --assume-role-policy-document $trustRef | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR al crear el rol. Abortando."; exit 1 }

    aws iam attach-role-policy `
        --role-name $ROLE_NAME `
        --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

    aws iam put-role-policy `
        --role-name $ROLE_NAME `
        --policy-name s3-access `
        --policy-document $s3Ref

    Remove-Item "$env:TEMP\trust_policy.json" -ErrorAction SilentlyContinue
    Remove-Item "$env:TEMP\s3_policy.json"    -ErrorAction SilentlyContinue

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
$functionInfo = aws lambda get-function --function-name $LAMBDA_NAME --region $AWS_REGION 2>$null | ConvertFrom-Json

if ($LASTEXITCODE -ne 0) {
    Write-Host "Creando funcion Lambda..."
    aws lambda create-function `
        --function-name $LAMBDA_NAME `
        --package-type Image `
        --code ImageUri=$IMAGE_URI `
        --role $LAMBDA_ROLE_ARN `
        --region $AWS_REGION `
        --timeout 300 `
        --memory-size 256 `
        --environment "Variables={FIRESTORE_COLLECTION=csv_imports,DEST_FOLDER=$PROCESSED_FOLDER,BATCH_SIZE=400}"
    Write-Host "Lambda creada."

} elseif ($functionInfo.Configuration.PackageType -eq "Zip") {
    Write-Host "La funcion existe como ZIP. Eliminando para recrear como Image..."
    aws lambda delete-function --function-name $LAMBDA_NAME --region $AWS_REGION
    Start-Sleep -Seconds 5
    aws lambda create-function `
        --function-name $LAMBDA_NAME `
        --package-type Image `
        --code ImageUri=$IMAGE_URI `
        --role $LAMBDA_ROLE_ARN `
        --region $AWS_REGION `
        --timeout 300 `
        --memory-size 256 `
        --environment "Variables={FIRESTORE_COLLECTION=csv_imports,DEST_FOLDER=$PROCESSED_FOLDER,BATCH_SIZE=400}"
    Write-Host "Lambda recreada como Image."

} else {
    Write-Host "La funcion ya existe como Image, actualizando imagen..."
    aws lambda update-function-code `
        --function-name $LAMBDA_NAME `
        --image-uri $IMAGE_URI `
        --region $AWS_REGION | Out-Null
    Write-Host "Lambda actualizada."
}

Write-Host "Esperando a que la Lambda este lista..."
aws lambda wait function-active --function-name $LAMBDA_NAME --region $AWS_REGION

# =============================================================
Write-Host ""
Write-Host "== PASO 7: Permiso S3 -> Lambda =="
aws lambda remove-permission --function-name $LAMBDA_NAME `
    --statement-id s3-trigger-permission --region $AWS_REGION 2>$null | Out-Null

aws lambda add-permission `
    --function-name $LAMBDA_NAME `
    --statement-id s3-trigger-permission `
    --action lambda:InvokeFunction `
    --principal s3.amazonaws.com `
    --source-arn "arn:aws:s3:::$S3_BUCKET" `
    --source-account $AWS_ACCOUNT_ID `
    --region $AWS_REGION | Out-Null

Write-Host "Permiso configurado."

# =============================================================
Write-Host ""
Write-Host "== PASO 8: Crear trigger S3 =="

$notifObj = [ordered]@{
    LambdaFunctionConfigurations = @(
        [ordered]@{
            LambdaFunctionArn = $LAMBDA_ARN
            Events            = @("s3:ObjectCreated:*")
            Filter            = [ordered]@{
                Key = [ordered]@{
                    FilterRules = @(
                        [ordered]@{ Name = "prefix"; Value = $INCOMING_FOLDER },
                        [ordered]@{ Name = "suffix"; Value = ".csv" }
                    )
                }
            }
        }
    )
}

$notifRef = Save-Json "$env:TEMP\s3_notification.json" $notifObj

aws s3api put-bucket-notification-configuration `
    --bucket $S3_BUCKET `
    --notification-configuration $notifRef

Remove-Item "$env:TEMP\s3_notification.json" -ErrorAction SilentlyContinue
Write-Host "Trigger configurado: $INCOMING_FOLDER*.csv -> $LAMBDA_NAME"

# =============================================================
Write-Host ""
Write-Host "============================================="
Write-Host " DESPLIEGUE COMPLETADO"
Write-Host "============================================="
Write-Host " Bucket     : s3://$S3_BUCKET"
Write-Host "   Entrada  : s3://$S3_BUCKET/$INCOMING_FOLDER"
Write-Host "   Procesado: s3://$S3_BUCKET/$PROCESSED_FOLDER"
Write-Host " Lambda     : $LAMBDA_NAME"
Write-Host " Imagen     : $IMAGE_URI"
Write-Host " Rol IAM    : $LAMBDA_ROLE_ARN"
Write-Host "============================================="
Write-Host ""
Write-Host "Para probar sube un CSV:"
Write-Host "  aws s3 cp tu_archivo.csv s3://$S3_BUCKET/$INCOMING_FOLDER"