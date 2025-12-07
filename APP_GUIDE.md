# Docker Deployment Guide

## Building and Running with Docker

### Method 1: Using Docker directly

1. **Build the Docker image:**
```bash
docker build -t ai-deployment-service .
```

2. **Run the container:**
```bash
docker run -d \
  --name ai-deployment \
  -p 5000:5000 \
  -v $(pwd)/ai_agents_deployment.sh:/app/ai_agents_deployment.sh:ro \
  -v $(pwd)/logs:/app/logs \
  ai-deployment-service
```

### Method 2: Using Docker Compose (Recommended)

1. **Start the service:**
```bash
docker-compose up -d
```

2. **View logs:**
```bash
docker-compose logs -f
```

3. **Stop the service:**
```bash
docker-compose down
```

## How to Call the Python Service

### 1. Health Check Endpoints

#### Basic Health Check
```bash
curl http://localhost:5000/
```

#### Simple Health Check (for monitoring)
```bash
curl http://localhost:5000/health
```

#### Detailed Health Check
```bash
curl http://localhost:5000/health/detailed
```

### 2. Quick Deploy (Your Predefined Parameters)

#### Using cURL (No parameters - uses defaults)
```bash
curl -X POST http://localhost:5000/deploy/quick \
  -H "Content-Type: application/json"
```

This will execute:
```bash
./ai_agents_deployment.sh devops-automation-rnd-01 tax-risk-detection 484c05f1-a0aa-4795-82ba-1cf856770bee
```

#### Using cURL (Override specific parameters)
```bash
curl -X POST http://localhost:5000/deploy/quick \
  -H "Content-Type: application/json" \
  -d '{
    "app_id": "custom-tax-agent"
  }'
```

#### Using PowerShell
```powershell
# Quick deploy with defaults
Invoke-RestMethod -Uri "http://localhost:5000/deploy/quick" -Method Post -ContentType "application/json"

# Quick deploy with override
$body = @{
    app_id = "custom-tax-agent"
} | ConvertTo-Json

Invoke-RestMethod -Uri "http://localhost:5000/deploy/quick" -Method Post -Body $body -ContentType "application/json"
```

#### Using Python
```python
import requests

# Quick deploy with defaults
response = requests.post('http://localhost:5000/deploy/quick')
result = response.json()
job_id = result['job_id']
print(f"Job started: {job_id}")

# Quick deploy with override
response = requests.post('http://localhost:5000/deploy/quick', json={
    'app_id': 'custom-tax-agent'
})
```

### 3. Custom Deploy (Fully Custom Parameters)

#### Using cURL
```bash
curl -X POST http://localhost:5000/deploy \
  -H "Content-Type: application/json" \
  -d '{
    "repo_url": "my-custom-repo",
    "app_id": "my-app-id", 
    "location_id": "my-location-id"
  }'
```

### 4. Monitor Deployment Status

#### Check Status
```bash
# Replace {job_id} with actual job ID from deployment response
curl http://localhost:5000/deploy/{job_id}/status
```

#### Get Logs
```bash
curl http://localhost:5000/deploy/{job_id}/logs
```

#### List All Jobs
```bash
curl http://localhost:5000/deploy/jobs
```

## Complete Workflow Example

```bash
# 1. Check if service is healthy
curl http://localhost:5000/health

# 2. Start a quick deployment
RESPONSE=$(curl -s -X POST http://localhost:5000/deploy/quick)
echo $RESPONSE

# 3. Extract job ID (using jq for JSON parsing)
JOB_ID=$(echo $RESPONSE | jq -r '.job_id')
echo "Job ID: $JOB_ID"

# 4. Monitor status
while true; do
  STATUS=$(curl -s http://localhost:5000/deploy/$JOB_ID/status | jq -r '.status')
  echo "Status: $STATUS"
  
  if [ "$STATUS" = "completed" ] || [ "$STATUS" = "failed" ]; then
    break
  fi
  
  sleep 5
done

# 5. Get final logs
curl http://localhost:5000/deploy/$JOB_ID/logs
```

## PowerShell Workflow Example

```powershell
# 1. Check service health
$health = Invoke-RestMethod -Uri "http://localhost:5000/health"
Write-Host "Service Status: $($health.status)"

# 2. Start deployment
$deployResponse = Invoke-RestMethod -Uri "http://localhost:5000/deploy/quick" -Method Post
$jobId = $deployResponse.job_id
Write-Host "Started job: $jobId"

# 3. Monitor status
do {
    Start-Sleep -Seconds 5
    $status = Invoke-RestMethod -Uri "http://localhost:5000/deploy/$jobId/status"
    Write-Host "Status: $($status.status)"
} while ($status.status -eq "pending" -or $status.status -eq "running")

# 4. Get logs
$logs = Invoke-RestMethod -Uri "http://localhost:5000/deploy/$jobId/logs"
$logs.logs | ForEach-Object { Write-Host $_ }
```

## API Response Examples

### Quick Deploy Response
```json
{
  "message": "Quick deployment started",
  "job_id": "123e4567-e89b-12d3-a456-426614174000",
  "repo_url": "devops-automation-rnd-01",
  "app_id": "tax-risk-detection", 
  "location_id": "484c05f1-a0aa-4795-82ba-1cf856770bee",
  "script_command": "./ai_agents_deployment.sh devops-automation-rnd-01 tax-risk-detection 484c05f1-a0aa-4795-82ba-1cf856770bee"
}
```

### Status Response
```json
{
  "job_id": "123e4567-e89b-12d3-a456-426614174000",
  "status": "running",
  "repo_url": "devops-automation-rnd-01",
  "app_id": "tax-risk-detection",
  "location_id": "484c05f1-a0aa-4795-82ba-1cf856770bee",
  "start_time": "2024-01-15T10:30:00.000000",
  "end_time": null
}
```

### Logs Response
```json
{
  "job_id": "123e4567-e89b-12d3-a456-426614174000",
  "status": "completed",
  "logs": [
    "Starting deployment process...",
    "Repository: devops-automation-rnd-01",
    "App ID: tax-risk-detection",
    "Location ID: 484c05f1-a0aa-4795-82ba-1cf856770bee",
    "Cloning repository...",
    "Building application...",
    "Deployment completed successfully"
  ],
  "error": null
}
```

## Environment Variables

When running the Docker container, you can set these environment variables:

```bash
docker run -d \
  --name ai-deployment \
  -p 5000:5000 \
  -e DEBUG=false \
  -e FLASK_ENV=production \
  -e PORT=5000 \
  ai-deployment-service
```

## Troubleshooting

### Container won't start
- Check if port 5000 is available: `netstat -an | grep 5000`
- Check Docker logs: `docker logs ai-deployment`

### Shell script not found
- Ensure `ai_agents_deployment.sh` is in the same directory as Dockerfile
- Check if script is executable: `ls -la ai_agents_deployment.sh`

### Health check failing
- Check if the service is responding: `curl http://localhost:5000/health`
- Check container logs: `docker-compose logs`

## Production Considerations

1. **Resource Limits**: Add resource limits to docker-compose.yml
2. **Secrets Management**: Use Docker secrets for sensitive data
3. **Reverse Proxy**: Put behind nginx or similar for SSL termination
4. **Monitoring**: Integrate with monitoring tools using health endpoints
5. **Logging**: Configure log aggregation for production use
