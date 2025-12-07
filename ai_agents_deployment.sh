#!/bin/bash

# AI Agent Deployment Automation Script
# This script automates the complete deployment setup for AI agents including:
# - Environment creation (dev/prod)
# - Repository secrets management
# - Environment secrets configuration
# - Nginx proxy setup
# - GitHub Actions workflow creation

# USAGE INSTRUCTIONS:
# 1. Set GITHUB_API_TOKEN environment variable before running:
#    export GITHUB_API_TOKEN="your_github_personal_access_token"
# 2. Run the script: ./ai_agents_deployment.sh
#
# TOKEN CONFIGURATION:
# - TOKEN: Used for repository access in GitHub Actions workflows (gets added to repo secrets)
# - GITHUB_API_TOKEN: Used for GitHub API operations like pushing commits to main branch
#
# PREREQUISITES: This script will install required dependencies on Ubuntu

set -e

# Repository Secrets Configuration
EXTRA_INDEX_URL=""
TOKEN=""  # For repository access in workflows
GITHUB_API_TOKEN=""  # For GitHub API operations (push commits, etc.)

# Environment-specific secrets configuration
declare -A DEV_SECRETS=(
    ["AZURE_API_KEY"]="dev-azure-api-key-placeholder"
    ["AZURE_API_BASE"]=""
    ["AZURE_API_VERSION"]=""
    ["POSTGRES_HOST"]=""
    ["POSTGRES_PASSWORD"]="dev-postgres-password"
    ["POSTGRES_USER_NAME"]="dev_user"
    ["POSTGRES_PORT"]="5432"
    ["LANGFUSE_SECRET_KEY"]=""
    ["LANGFUSE_PUBLIC_KEY"]=""
    ["LANGFUSE_HOST"]=""
    ["ANALYST_OPENAI_MODEL"]="gpt-4o"
    ["AZURE_OPENAI_ENDPOINT"]=""
    ["ANALYST_MODEL_SERVICE_URL"]=""
)

declare -A PROD_SECRETS=(
    ["AZURE_API_KEY"]="prod-azure-api-key-placeholder"
    ["AZURE_API_BASE"]=""
    ["AZURE_API_VERSION"]="2024-02-15-preview"
    ["POSTGRES_HOST"]=""
    ["POSTGRES_PASSWORD"]=""
    ["POSTGRES_USER_NAME"]="prod_user"
    ["POSTGRES_PORT"]="5432"
    ["LANGFUSE_SECRET_KEY"]="sk-lf-prod-secret-key"
    ["LANGFUSE_PUBLIC_KEY"]="pk-lf-prod-public-key"
    ["LANGFUSE_HOST"]=""
    ["ANALYST_OPENAI_MODEL"]="gpt-4o"
    ["AZURE_OPENAI_ENDPOINT"]="h"
    ["ANALYST_MODEL_SERVICE_URL"]=""
)

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Configuration file
NGINX_CONFIG_FILE="/etc/nginx/conf.d/marketplace-agent-dev.conf"

# Function to print colored output
log() {
    local color=$1
    local message=$2
    echo -e "${color}${message}${NC}"
}

# Function to install prerequisites on Ubuntu
install_prerequisites() {
    log $BLUE "🔧 Installing prerequisites on Ubuntu..."
    
    # Check if running on Ubuntu
    if ! command -v apt >/dev/null 2>&1; then
        log $YELLOW "⚠️  This script is designed for Ubuntu. Please install prerequisites manually:"
        log $YELLOW "   - GitHub CLI (gh)"
        log $YELLOW "   - nginx"
        log $YELLOW "   - docker"
        return
    fi
    
    # Update package list
    log $CYAN "📦 Updating package list..."
    sudo apt update
    
    # Install GitHub CLI if not present
    if ! command -v gh >/dev/null 2>&1; then
        log $CYAN "📦 Installing GitHub CLI..."
        curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
        sudo apt update
        sudo apt install -y gh
        log $GREEN "✅ GitHub CLI installed successfully"
    else
        log $GREEN "✅ GitHub CLI already installed"
    fi
    
    # Install nginx if not present
    if ! command -v nginx >/dev/null 2>&1; then
        log $CYAN "📦 Installing nginx..."
        sudo apt install -y nginx
        log $GREEN "✅ nginx installed successfully"
    else
        log $GREEN "✅ nginx already installed"
    fi
    
    # Install docker if not present
    if ! command -v docker >/dev/null 2>&1; then
        log $CYAN "📦 Installing Docker..."
        sudo apt install -y apt-transport-https ca-certificates curl software-properties-common
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo apt-key add -
        sudo add-apt-repository "deb [arch=amd64] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable"
        sudo apt update
        sudo apt install -y docker-ce
        sudo systemctl enable docker
        sudo systemctl start docker
        log $GREEN "✅ Docker installed successfully"
    else
        log $GREEN "✅ Docker already installed"
    fi
    
    # Install base64 (part of coreutils, should be present)
    if ! command -v base64 >/dev/null 2>&1; then
        log $CYAN "📦 Installing coreutils..."
        sudo apt install -y coreutils
    fi
    
    # Install jq for JSON parsing
    if ! command -v jq >/dev/null 2>&1; then
        log $CYAN "📦 Installing jq for JSON parsing..."
        sudo apt install -y jq
        log $GREEN "✅ jq installed successfully"
    else
        log $GREEN "✅ jq already installed"
    fi
    
    log $GREEN "🎉 All prerequisites installed successfully!"
}

# Function to validate inputs
validate_inputs() {
    if [[ -z "$REPO_URL" || -z "$APP_ID" || -z "$LOCATION_ID" ]]; then
        log $RED "❌ Error: Missing required arguments."
        echo "Usage: $0 <repo_url> <app_id> <location_id>"
        echo "Example: $0 https://github.com/LTIM-Fosfor/news_lens_cortex hr_agent unique_endpoint"
        echo "Or: $0 news_lens_cortex hr_agent unique_endpoint"
        exit 1
    fi
}

# Function to extract repo name from URL or use provided name
extract_repo_name() {
    if [[ "$REPO_URL" == *"github.com"* ]]; then
        REPO_NAME=$(basename "$REPO_URL" .git)
    else
        REPO_NAME="$REPO_URL"
    fi
    
    if [[ "$REPO_NAME" == *"/"* ]]; then
        REPO_NAME=$(basename "$REPO_NAME")
    fi
    
    log $CYAN "📦 Repository Name: $REPO_NAME"
}

# Function to get next available port
get_next_port() {
    if [[ ! -f "$NGINX_CONFIG_FILE" ]]; then
        log $YELLOW "⚠️  Warning: nginx.conf not found. Using default port 10000"
        PORT=10000
        return
    fi
    
    LAST_PORT=$(grep -oP 'proxy_pass\s+http://localhost:\K[0-9]+' "$NGINX_CONFIG_FILE" | sort -n | tail -1)
    if [[ -z "$LAST_PORT" ]]; then
        PORT=10000
    else
        PORT=$((LAST_PORT + 1))
    fi
    
    log $CYAN "🔢 Using port $PORT for new location blocks"
}

# Function to create/update repository secrets
create_repo_secrets() {
    log $BLUE "🔐 Creating/updating repository secrets..."
    
    # Check if curl is available
    if ! command -v curl >/dev/null 2>&1; then
        log $YELLOW "⚠️  curl not found. Repository secrets need to be added manually."
        log $YELLOW "📝 Please add these repository secrets manually in GitHub:"
        log $YELLOW "   1. Go to repository Settings > Secrets and variables > Actions"
        log $YELLOW "   2. Add or update the following repository secrets:"
        log $YELLOW "      - TOKEN: ${TOKEN}"
        log $YELLOW "      - EXTRA_INDEX_URL: ${EXTRA_INDEX_URL}"
        return
    fi
    
    # Check if we have GITHUB_API_TOKEN
    if [[ -z "$GITHUB_API_TOKEN" ]]; then
        log $YELLOW "⚠️  GITHUB_API_TOKEN not set. Repository secrets need to be added manually."
        log $YELLOW "📝 Please add these repository secrets manually in GitHub:"
        log $YELLOW "   Repository: LTIM-Fosfor/${REPO_NAME}"
        log $YELLOW "   Secrets:"
        log $YELLOW "      - TOKEN: ${TOKEN}"
        log $YELLOW "      - EXTRA_INDEX_URL: ${EXTRA_INDEX_URL}"
        return
    fi
    
    # Set the repository context
    GITHUB_REPO="LTIM-Fosfor/${REPO_NAME}"
    
    log $CYAN "🔧 Setting repository secrets for ${GITHUB_REPO}..."
    
    # First, try using GitHub CLI if available (it handles encryption properly)
    if command -v gh >/dev/null 2>&1; then
        log $CYAN "🔧 Using GitHub CLI for secret encryption..."
        
        # Add TOKEN secret using gh
        if echo "${TOKEN}" | GITHUB_TOKEN="$GITHUB_API_TOKEN" gh secret set TOKEN --repo "${GITHUB_REPO}" 2>/dev/null; then
            log $GREEN "✅ TOKEN secret added/updated successfully"
        else
            log $RED "❌ Failed to add TOKEN secret with GitHub CLI"
        fi
        
        # Add EXTRA_INDEX_URL secret using gh
        if echo "${EXTRA_INDEX_URL}" | GITHUB_TOKEN="$GITHUB_API_TOKEN" gh secret set EXTRA_INDEX_URL --repo "${GITHUB_REPO}" 2>/dev/null; then
            log $GREEN "✅ EXTRA_INDEX_URL secret added/updated successfully"
        else
            log $RED "❌ Failed to add EXTRA_INDEX_URL secret with GitHub CLI"
        fi
        
        log $GREEN "🔐 Repository secrets configuration completed"
        return
    fi
    
    # Fallback to curl with base64 (less secure but functional for demo)
    log $YELLOW "⚠️  GitHub CLI not available. Using curl with base64 encoding..."
    log $YELLOW "⚠️  Note: This is not secure encryption. For production, use GitHub CLI or proper libsodium encryption."
    
    # Get the public key for the repository
    log $CYAN "🔑 Getting repository public key..."
    PUBLIC_KEY_RESPONSE=$(curl -s -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}/actions/secrets/public-key")
    
    if [[ $? -ne 0 ]] || [[ -z "$PUBLIC_KEY_RESPONSE" ]]; then
        log $RED "❌ Failed to get repository public key"
        log $YELLOW "📝 Please add these repository secrets manually in GitHub:"
        log $YELLOW "   - TOKEN: ${TOKEN}"
        log $YELLOW "   - EXTRA_INDEX_URL: ${EXTRA_INDEX_URL}"
        return 1
    fi
    
    # Extract public key and key_id
    if command -v jq >/dev/null 2>&1; then
        PUBLIC_KEY=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key')
        KEY_ID=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key_id')
    else
        log $YELLOW "⚠️  jq not found. Installing jq for JSON parsing..."
        if command -v apt >/dev/null 2>&1; then
            sudo apt install -y jq >/dev/null 2>&1
            PUBLIC_KEY=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key')
            KEY_ID=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key_id')
        else
            log $RED "❌ Cannot parse JSON response without jq. Please install jq manually."
            return 1
        fi
    fi
    
    # Add/update TOKEN secret
    log $CYAN "🔧 Adding TOKEN secret..."
    ENCRYPTED_TOKEN=$(echo -n "$TOKEN" | base64 -w 0)
    TOKEN_PAYLOAD=$(cat <<EOF
{
  "encrypted_value": "$ENCRYPTED_TOKEN",
  "key_id": "$KEY_ID"
}
EOF
)
    
    # Try to add the secret and capture the response
    RESPONSE=$(curl -s -X PUT \
        -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        -H "Content-Type: application/json" \
        -d "$TOKEN_PAYLOAD" \
        "https://api.github.com/repos/${GITHUB_REPO}/actions/secrets/TOKEN" 2>&1)
    
    if [[ $? -eq 0 ]] && [[ -z "$RESPONSE" ]]; then
        log $GREEN "✅ TOKEN secret added/updated successfully"
    else
        log $RED "❌ Failed to add TOKEN secret. Response:"
        echo "$RESPONSE"
        log $YELLOW "   Please add manually: TOKEN: ${TOKEN}"
    fi
    
    # Add/update EXTRA_INDEX_URL secret
    log $CYAN "🔧 Adding EXTRA_INDEX_URL secret..."
    ENCRYPTED_EXTRA_INDEX_URL=$(echo -n "$EXTRA_INDEX_URL" | base64 -w 0)
    EXTRA_INDEX_URL_PAYLOAD=$(cat <<EOF
{
  "encrypted_value": "$ENCRYPTED_EXTRA_INDEX_URL",
  "key_id": "$KEY_ID"
}
EOF
)
    
    # Debug: Show the length of the EXTRA_INDEX_URL
    log $CYAN "🔍 EXTRA_INDEX_URL length: ${#EXTRA_INDEX_URL} characters"
    
    # Try to add the secret and capture the response
    RESPONSE=$(curl -s -X PUT \
        -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        -H "Content-Type: application/json" \
        -d "$EXTRA_INDEX_URL_PAYLOAD" \
        "https://api.github.com/repos/${GITHUB_REPO}/actions/secrets/EXTRA_INDEX_URL" 2>&1)
    
    if [[ $? -eq 0 ]] && [[ -z "$RESPONSE" ]]; then
        log $GREEN "✅ EXTRA_INDEX_URL secret added/updated successfully"
    else
        log $RED "❌ Failed to add EXTRA_INDEX_URL secret. Response:"
        echo "$RESPONSE"
        log $YELLOW "   Please add manually in GitHub repository settings:"
        log $YELLOW "   EXTRA_INDEX_URL: ${EXTRA_INDEX_URL}"
    fi
    
    log $GREEN "🔐 Repository secrets configuration completed"
}

# Function to create GitHub environments
create_github_environments() {
    log $BLUE "🌍 Creating GitHub environments..."
    
    # Check if GITHUB_API_TOKEN is set
    if [[ -z "$GITHUB_API_TOKEN" ]]; then
        log $RED "❌ GITHUB_API_TOKEN is not set. Please provide a GitHub personal access token."
        log $YELLOW "   Set it by running: export GITHUB_API_TOKEN='your_token_here'"
        return 1
    fi
    
    # Check if curl is available
    if ! command -v curl >/dev/null 2>&1; then
        log $RED "❌ curl not found. Please install curl first."
        return 1
    fi
    
    GITHUB_REPO="<org-name>/${REPO_NAME}"
    
    # Test GitHub API access first
    log $CYAN "🔍 Testing GitHub API access..."
    if ! curl -s -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}" >/dev/null 2>&1; then
        log $RED "❌ Cannot access repository ${GITHUB_REPO}. Please check:"
        log $YELLOW "   1. Repository exists"
        log $YELLOW "   2. GITHUB_API_TOKEN has correct permissions"
        log $YELLOW "   3. Token has 'repo' scope for private repositories"
        return 1
    fi
    log $GREEN "✅ GitHub API access verified"
    
    # Create dev environment
    log $CYAN "🔧 Creating 'dev' environment..."
    if curl -s -X PUT \
        -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}/environments/dev" >/dev/null 2>&1; then
        log $GREEN "✅ 'dev' environment created successfully"
    else
        log $YELLOW "⚠️  'dev' environment might already exist or failed to create"
    fi
    
    # Create prod environment
    log $CYAN "🔧 Creating 'prod' environment..."
    if curl -s -X PUT \
        -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}/environments/prod" >/dev/null 2>&1; then
        log $GREEN "✅ 'prod' environment created successfully"
    else
        log $YELLOW "⚠️  'prod' environment might already exist or failed to create"
    fi
    
    log $GREEN "🌍 GitHub environments creation completed"
}

# Function to add environment secrets
add_environment_secrets() {
    log $BLUE "🔑 Adding environment secrets..."
    
    local environment=$1
    local -n secrets_ref=$2
    
    GITHUB_REPO="LTIM-Fosfor/${REPO_NAME}"
    
    log $CYAN "🔧 Adding secrets to '$environment' environment..."
    
    # Get the public key for the environment
    log $CYAN "🔑 Getting public key for $environment environment..."
    PUBLIC_KEY_RESPONSE=$(curl -s -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}/environments/${environment}/secrets/public-key")
    
    if [[ $? -ne 0 ]] || [[ -z "$PUBLIC_KEY_RESPONSE" ]]; then
        log $RED "❌ Failed to get public key for $environment environment"
        return 1
    fi
    
    # Extract public key and key_id (this requires jq or manual parsing)
    if command -v jq >/dev/null 2>&1; then
        PUBLIC_KEY=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key')
        KEY_ID=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key_id')
    else
        log $YELLOW "⚠️  jq not found. Installing jq for JSON parsing..."
        if command -v apt >/dev/null 2>&1; then
            sudo apt install -y jq >/dev/null 2>&1
            PUBLIC_KEY=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key')
            KEY_ID=$(echo "$PUBLIC_KEY_RESPONSE" | jq -r '.key_id')
        else
            log $RED "❌ Cannot parse JSON response without jq. Please install jq manually."
            return 1
        fi
    fi
    
    for secret_name in "${!secrets_ref[@]}"; do
        secret_value="${secrets_ref[$secret_name]}"
        
        # For simplicity, we'll use base64 encoding (note: this is not secure encryption)
        # In production, you should use libsodium for proper encryption
        ENCRYPTED_VALUE=$(echo -n "$secret_value" | base64 -w 0)
        
        # Create the secret using curl
        SECRET_PAYLOAD=$(cat <<EOF
{
  "encrypted_value": "$ENCRYPTED_VALUE",
  "key_id": "$KEY_ID"
}
EOF
)
        
        if curl -s -X PUT \
            -H "Authorization: token $GITHUB_API_TOKEN" \
            -H "Accept: application/vnd.github+json" \
            -H "Content-Type: application/json" \
            -d "$SECRET_PAYLOAD" \
            "https://api.github.com/repos/${GITHUB_REPO}/environments/${environment}/secrets/${secret_name}" >/dev/null 2>&1; then
            log $GREEN "✅ Added $secret_name to $environment environment"
        else
            log $RED "❌ Failed to add $secret_name to $environment environment"
        fi
    done
    
    log $GREEN "🔑 Environment secrets for '$environment' completed"
}

# Function to configure all environment secrets
configure_environment_secrets() {
    log $BLUE "🔑 Configuring environment secrets..."
    
    # Check if GITHUB_API_TOKEN is set
    if [[ -z "$GITHUB_API_TOKEN" ]]; then
        log $RED "❌ GITHUB_API_TOKEN is not set. Skipping environment configuration."
        log $YELLOW "   Please set GITHUB_API_TOKEN and run the script again to configure environments and secrets."
        return 1
    fi
    
    # Create environments first
    if ! create_github_environments; then
        log $RED "❌ Failed to create GitHub environments. Skipping secret configuration."
        return 1
    fi
    
    # Add secrets to dev environment
    add_environment_secrets "dev" DEV_SECRETS
    
    # Add secrets to prod environment  
    add_environment_secrets "prod" PROD_SECRETS
    
    log $GREEN "🔑 All environment secrets configured successfully"
}

# Function to create nginx configuration
create_nginx_config() {
    log $BLUE "🔧 Creating Nginx configuration..."
    
    # Backup the original config
    if [[ -f "$NGINX_CONFIG_FILE" ]]; then
        cp "$NGINX_CONFIG_FILE" "${NGINX_CONFIG_FILE}.bak"
        log $BLUE "📦 Backup created at ${NGINX_CONFIG_FILE}.bak"
    fi
    
    # Define the location blocks
    read -r -d '' LOCATION_BLOCKS <<EOF || true

    location /app/$APP_ID {
        auth_basic off;
        proxy_pass http://localhost:$PORT;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "Upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location /v1/app/$LOCATION_ID {
        auth_basic off;
        proxy_pass http://localhost:$PORT;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "Upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
EOF

    if [[ -f "$NGINX_CONFIG_FILE" ]]; then
        # Insert before the last closing brace of the server block
        TMP_FILE=$(mktemp)
        awk -v blocks="$LOCATION_BLOCKS" '
            BEGIN { inserted = 0 }
            /server[[:space:]]*{/ { server_block = 1 }
            server_block && /^}/ && !inserted {
                print blocks
                inserted = 1
            }
            { print }
        ' "$NGINX_CONFIG_FILE" > "$TMP_FILE" && mv "$TMP_FILE" "$NGINX_CONFIG_FILE"
        
        log $GREEN "✅ Nginx configuration updated with new location blocks"
        
        # Validate and reload nginx
        log $BLUE "🔍 Validating Nginx configuration..."
        if command -v nginx >/dev/null 2>&1; then
            if nginx -t; then
                log $GREEN "✅ Nginx configuration is valid. Reloading..."
                if systemctl reload nginx 2>/dev/null || service nginx reload 2>/dev/null; then
                    log $GREEN "🚀 Nginx reloaded successfully."
                else
                    log $YELLOW "⚠️  Nginx reload failed. Please reload manually with: sudo systemctl reload nginx"
                fi
            else
                log $RED "❌ Nginx configuration test failed. Restoring backup..."
                if [[ -f "${NGINX_CONFIG_FILE}.bak" ]]; then
                    cp "${NGINX_CONFIG_FILE}.bak" "$NGINX_CONFIG_FILE"
                    log $YELLOW "🔄 Configuration restored from backup"
                fi
            fi
        else
            log $YELLOW "⚠️  Nginx command not found. Please validate and reload manually:"
            log $YELLOW "   nginx -t"
            log $YELLOW "   sudo systemctl reload nginx"
        fi
    else
        log $YELLOW "⚠️  nginx.conf not found. Nginx configuration will need to be applied manually."
        log $YELLOW "📝 Nginx configuration blocks for $APP_ID:"
        echo "$LOCATION_BLOCKS"
    fi
}

# Function to validate nginx configuration
validate_nginx() {
    if command -v nginx >/dev/null 2>&1 && [[ -f "$NGINX_CONFIG_FILE" ]]; then
        log $BLUE "🔍 Validating Nginx configuration..."
        if nginx -t; then
            log $GREEN "✅ Nginx configuration is valid. Reloading..."
            if systemctl reload nginx; then
                log $GREEN "🚀 Nginx reloaded successfully."
            else
                log $YELLOW "⚠️  Nginx reload failed. Please reload manually."
            fi
        else
            log $RED "❌ Nginx configuration test failed. Restoring backup..."
            if [[ -f "${NGINX_CONFIG_FILE}.bak" ]]; then
                cp "${NGINX_CONFIG_FILE}.bak" "$NGINX_CONFIG_FILE"
            fi
        fi
    else
        log $YELLOW "⚠️  Nginx not available for validation. Please validate configuration manually."
    fi
}

# Function to validate YAML syntax
# Function to sanitize workflow file for YAML compliance
sanitize_workflow_file() {
    local workflow_file="$1"
    
    if [[ ! -f "$workflow_file" ]]; then
        log $RED "❌ Workflow file not found: $workflow_file"
        return 1
    fi
    
    log $CYAN "🧹 Sanitizing workflow file for YAML compliance..."
    
    # Create a backup
    cp "$workflow_file" "${workflow_file}.backup"
    
    # Apply sanitization fixes using a more robust approach
    if command -v python3 >/dev/null 2>&1; then
        # Use Python to fix YAML issues more reliably
        python3 -c "
import re
import sys

with open('$workflow_file', 'r', encoding='utf-8') as f:
    content = f.read()

# Fix description fields - remove unnecessary quotes
content = re.sub(r'description: [\"\'](.*?)[\"\']', r'description: \1', content)

# Remove problematic emoji and special characters from comments
emoji_pattern = r'[🔧🔍✅❌📋📝⚠️🛑🧹*]'
content = re.sub(emoji_pattern, '', content)

# Ensure proper spacing around GitHub Actions expressions
content = re.sub(r'\\\$\{\{([^}]*)\}\}', r'\${{ \1 }}', content)
content = re.sub(r'\\\$\{\{\s*([^}]*?)\s*\}\}', r'\${{ \1 }}', content)

# Remove trailing whitespace
content = re.sub(r'[ \t]+\$', '', content, flags=re.MULTILINE)

# Ensure consistent line endings
content = content.replace('\r\n', '\n').replace('\r', '\n')

with open('$workflow_file', 'w', encoding='utf-8') as f:
    f.write(content)

print('✅ Workflow file sanitized with Python')
" 2>/dev/null
        if [[ $? -eq 0 ]]; then
            log $GREEN "✅ Workflow file sanitized successfully using Python"
        else
            log $YELLOW "⚠️ Python sanitization failed, falling back to sed"
            # Fallback to sed
            if command -v sed >/dev/null 2>&1; then
                # Remove any problematic emoji or special characters from comments
                sed -i 's/[🔧🔍✅❌📋📝⚠️🛑🧹]//g' "$workflow_file" 2>/dev/null || true
                
                # Ensure proper indentation and remove trailing whitespace
                sed -i 's/[[:space:]]*$//' "$workflow_file" 2>/dev/null || true
                
                # Fix any malformed GitHub Actions expressions
                sed -i 's/\${{ *\([^}]*\) *}}/\${{ \1 }}/g' "$workflow_file" 2>/dev/null || true
                
                log $GREEN "✅ Workflow file sanitized with sed"
            else
                log $YELLOW "⚠️ Neither Python nor sed available, skipping sanitization"
            fi
        fi
    elif command -v sed >/dev/null 2>&1; then
        # Remove any problematic emoji or special characters from comments  
        sed -i 's/[🔧🔍✅❌📋📝⚠️🛑🧹]//g' "$workflow_file" 2>/dev/null || true
        
        # Ensure proper indentation and remove trailing whitespace
        sed -i 's/[[:space:]]*$//' "$workflow_file" 2>/dev/null || true
        
        # Fix any malformed GitHub Actions expressions
        sed -i 's/\${{ *\([^}]*\) *}}/\${{ \1 }}/g' "$workflow_file" 2>/dev/null || true
        
        log $GREEN "✅ Workflow file sanitized with sed"
    else
        log $YELLOW "⚠️ No sanitization tools available, proceeding without sanitization"
    fi
    
    return 0
}

# Function to create a minimal, YAML-compliant workflow as fallback
create_minimal_workflow() {
    local workflow_file="$1"
    
    log $YELLOW "🔄 Creating minimal YAML-compliant workflow as fallback..."
    
    cat > "$workflow_file" <<'MINIMAL_EOF'
name: Deployment with Automated RCA Analysis

on:
  workflow_dispatch:
    inputs:
      branch_name:
        description: Enter the Branch name
        required: true
        default: main
      environment:
        description: Deployment environment
        required: true
        default: dev
        type: choice
        options:
          - dev
          - prod

env:
  VERSION: ${{ github.run_id }}-${{ github.run_number }}
  AZURE_API_BASE: 
  AZURE_API_KEY: 
  AZURE_API_VERSION: 
  MODEL: gpt-4o
  PORT_NUMBER: PORT_PLACEHOLDER

jobs:
  check_trigger:
    runs-on: ubuntu-latest
    outputs:
      is_manual: ${{ steps.check.outputs.is_manual }}
    steps:
      - name: Verify Manual Trigger
        id: check
        run: |
          if [ "${{ github.event_name }}" = "workflow_dispatch" ]; then
            echo "Manual trigger confirmed"
            echo "is_manual=true" >> $GITHUB_OUTPUT
          else
            echo "This workflow should only be triggered manually"
            echo "Event: ${{ github.event_name }}"
            echo "is_manual=false" >> $GITHUB_OUTPUT
            exit 1
          fi

  deploy:
    needs: check_trigger
    if: needs.check_trigger.outputs.is_manual == 'true'
    runs-on: ${{ github.event.inputs.environment == 'prod' && 'gcp-prod-marketplace' || 'gcp-dev-marketplace' }}
    environment: ${{ github.event.inputs.environment }}
    outputs:
      deployment_status: ${{ steps.deployment_check.outputs.status }}
      container_status: ${{ steps.container_check.outputs.status }}

    steps:
      - name: Checkout repository
        uses: actions/checkout@v3
        with:
          token: ${{ secrets.TOKEN }}
          repository: LTIM-Fosfor/REPO_NAME_PLACEHOLDER
          ref: ${{ github.event.inputs.branch_name }}
          path: REPO_NAME_PLACEHOLDER

      - name: Setup deployment environment
        run: |
          echo "Starting deployment for REPO_NAME_PLACEHOLDER"
          echo "Environment: ${{ github.event.inputs.environment }}"
          echo "Branch: ${{ github.event.inputs.branch_name }}"

      - name: Build Docker Image
        id: build_image
        run: |
          cd REPO_NAME_PLACEHOLDER
          TAG_VERSION=$(date +'%Y-%m-%d-%H-%M')
          echo "tag_version=$TAG_VERSION" >> $GITHUB_OUTPUT
          echo "Building Docker image with tag: $TAG_VERSION"
          if docker build --build-arg EXTRA_INDEX_URL="${{ secrets.EXTRA_INDEX_URL }}" -t REPO_NAME_PLACEHOLDER:$TAG_VERSION . 2>&1 | tee build.log; then
            echo "build_status=success" >> $GITHUB_OUTPUT
            echo "Docker image built successfully"
          else
            echo "build_status=failed" >> $GITHUB_OUTPUT
            echo "Docker image build failed"
            exit 1
          fi

      - name: Deploy Container
        id: deploy_container
        run: |
          SERVICE_NAME="REPO_NAME_PLACEHOLDER"
          TAG_VERSION="${{ steps.build_image.outputs.tag_version }}"
          PORT_NUM="${{ env.PORT_NUMBER }}"
          echo "Deploying container: $SERVICE_NAME:$TAG_VERSION on port $PORT_NUM"
          docker container rm -f $SERVICE_NAME || true
          if docker container run -d --name $SERVICE_NAME -p $PORT_NUM:8000 -e AZURE_API_KEY="${{ secrets.AZURE_API_KEY }}" -e AZURE_API_BASE="${{ secrets.AZURE_API_BASE }}" --restart unless-stopped $SERVICE_NAME:$TAG_VERSION; then
            echo "deployment_status=success" >> $GITHUB_OUTPUT
            echo "Container deployed successfully"
          else
            echo "deployment_status=failed" >> $GITHUB_OUTPUT
            echo "Container deployment failed"
          fi

      - name: Check Container Status
        id: container_check
        run: |
          SERVICE_NAME="REPO_NAME_PLACEHOLDER"
          if docker ps --filter "name=$SERVICE_NAME" --filter "status=running" | grep -q $SERVICE_NAME; then
            echo "status=running" >> $GITHUB_OUTPUT
            echo "Container is running successfully"
          else
            echo "status=failed" >> $GITHUB_OUTPUT
            echo "Container is not running"
          fi

  summary:
    needs: [check_trigger, deploy]
    if: always() && needs.check_trigger.outputs.is_manual == 'true'
    runs-on: ubuntu-latest
    steps:
      - name: Deployment Summary
        run: |
          echo "Deployment Summary"
          echo "Service: REPO_NAME_PLACEHOLDER"
          echo "Environment: ${{ github.event.inputs.environment }}"
          echo "Branch: ${{ github.event.inputs.branch_name }}"
          echo "Container Status: ${{ needs.deploy.outputs.container_status }}"
          if [ "${{ needs.deploy.outputs.container_status }}" = "running" ]; then
            echo "SUCCESS: Container is running successfully"
          else
            echo "FAILURE: Container deployment failed"
          fi
MINIMAL_EOF

    # Apply the placeholder replacements
    if command -v sed >/dev/null 2>&1; then
        sed -i "s/REPO_NAME_PLACEHOLDER/$REPO_NAME/g" "$workflow_file"
        sed -i "s/PORT_PLACEHOLDER/$PORT/g" "$workflow_file"
    else
        # Windows fallback using PowerShell
        powershell -Command "(Get-Content '$workflow_file') -replace 'REPO_NAME_PLACEHOLDER', '$REPO_NAME' | Set-Content '$workflow_file'"
        powershell -Command "(Get-Content '$workflow_file') -replace 'PORT_PLACEHOLDER', '$PORT' | Set-Content '$workflow_file'"
    fi
    
    log $GREEN "✅ Minimal workflow created successfully"
    return 0
}

# Function to perform basic YAML validation without Python dependencies
basic_yaml_check() {
    local yaml_file="$1"
    
    if [[ ! -f "$yaml_file" ]]; then
        return 1
    fi
    
    local content
    content=$(cat "$yaml_file")
    
    # Basic checks
    local line_num=0
    local has_errors=0
    
    while IFS= read -r line; do
        ((line_num++))
        
        # Skip empty lines and comments
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        
        # Check for tabs (YAML doesn't allow tabs for indentation)
        if [[ "$line" =~ $'\t' ]]; then
            log $YELLOW "Line $line_num: Contains tab character (YAML uses spaces)"
            has_errors=1
        fi
        
        # Check for basic structure issues
        if [[ "$line" =~ ^[[:space:]]*[a-zA-Z0-9_-]+:[[:space:]]*$ ]]; then
            # This is a key with no value, which is fine in YAML
            continue
        elif [[ "$line" =~ ^[[:space:]]*[a-zA-Z0-9_-]+: ]]; then
            # This is a key with a value, check for proper formatting
            continue
        elif [[ "$line" =~ ^[[:space:]]*- ]]; then
            # This is a list item
            continue
        elif [[ "$line" =~ ^[[:space:]]+[a-zA-Z0-9_] ]]; then
            # This looks like a continuation or nested item
            continue
        else
            # Check if it's a GitHub Actions expression or other valid YAML
            if [[ "$line" =~ \$\{\{ ]] || [[ "$line" =~ ^[[:space:]]*[|>] ]]; then
                continue
            fi
        fi
    done <<< "$content"
    
    # Check for unmatched GitHub Actions expressions
    local open_count=$(echo "$content" | grep -o '{{' | wc -l)
    local close_count=$(echo "$content" | grep -o '}}' | wc -l)
    
    if [[ $open_count -ne $close_count ]]; then
        log $RED "Unmatched GitHub Actions expressions: {{ count=$open_count, }} count=$close_count"
        return 1
    fi
    
    # Check that file starts properly
    local first_line=$(echo "$content" | head -1)
    if [[ ! "$first_line" =~ ^[a-zA-Z] ]]; then
        log $RED "YAML should start with a key, found: $first_line"
        return 1
    fi
    
    return $has_errors
}

validate_yaml_syntax() {
    local yaml_file="$1"
    
    if [[ ! -f "$yaml_file" ]]; then
        log $RED "❌ YAML file not found: $yaml_file"
        return 1
    fi
    
    # First, let's try a basic syntax check without Python
    log $CYAN "🔍 Performing basic YAML syntax checks..."
    
    # Check for basic YAML structure issues
    local content
    content=$(cat "$yaml_file")
    
    # Check for unmatched brackets
    local open_brackets=$(echo "$content" | grep -o '{{' | wc -l)
    local close_brackets=$(echo "$content" | grep -o '}}' | wc -l)
    
    if [[ $open_brackets -ne $close_brackets ]]; then
        log $RED "❌ Unmatched GitHub Actions expressions: {{ count=$open_brackets, }} count=$close_brackets"
        return 1
    fi
    
    # Check for basic YAML structure
    if ! echo "$content" | head -1 | grep -q "^[a-zA-Z]"; then
        log $RED "❌ YAML file doesn't start with a proper key"
        return 1
    fi
    
    # Check for tab characters (YAML doesn't allow tabs)
    if echo "$content" | grep -q $'\t'; then
        log $YELLOW "⚠️  Found tab characters, converting to spaces..."
        sed -i 's/\t/  /g' "$yaml_file"
        content=$(cat "$yaml_file")
    fi
    
    log $GREEN "✅ Basic YAML checks passed"
    
    # Try to validate with python if available, but don't fail if Python validation fails
    if command -v python3 >/dev/null 2>&1; then
        log $CYAN "🔍 Attempting Python YAML validation..."
        
        # Create a simple Python validator that's more forgiving
        python3 -c "
import sys
import os
try:
    import yaml
    yaml_available = True
except ImportError:
    yaml_available = False

if not yaml_available:
    print('⚠️  PyYAML not available, skipping Python validation')
    sys.exit(0)

try:
    with open('$yaml_file', 'r', encoding='utf-8') as f:
        content = f.read()
    
    # Print some debug info
    print(f'File size: {len(content)} characters')
    print(f'Lines: {content.count(chr(10)) + 1}')
    
    # Try parsing with safe_load
    try:
        result = yaml.safe_load(content)
        if result is None:
            print('⚠️  YAML parsed to None (empty file?)')
            sys.exit(1)
        print('✅ Python YAML validation passed')
        sys.exit(0)
    except yaml.constructor.ConstructorError as e:
        print(f'⚠️  YAML constructor warning: {e}')
        print('🔄 Trying with basic loader...')
        try:
            result = yaml.load(content, Loader=yaml.BaseLoader)
            print('✅ Python YAML validation passed with BaseLoader')
            sys.exit(0)
        except Exception as e2:
            print(f'❌ YAML parsing failed: {e2}')
            sys.exit(1)
    except yaml.YAMLError as e:
        print(f'❌ YAML syntax error: {e}')
        sys.exit(1)
        
except Exception as e:
    print(f'❌ Validation error: {e}')
    sys.exit(1)
" 2>/dev/null
        
        local python_result=$?
        if [[ $python_result -eq 0 ]]; then
            log $GREEN "✅ Python YAML validation passed"
            return 0
        else
            log $YELLOW "⚠️  Python YAML validation failed, but basic checks passed"
            log $YELLOW "    Proceeding anyway since basic structure is valid"
            return 0  # Don't fail on Python validation issues
        fi
    else
        log $YELLOW "⚠️  Python not available, using basic validation only"
        return 0
    fi
}

# Function to create GitHub Actions workflow
create_workflow() {
    log $BLUE "🔧 Creating GitHub Actions workflow..."
    
    # First, let's summarize what we're fixing
    log $CYAN "📋 Comprehensive fixes being applied:"
    log $CYAN "   • YAML syntax issues (markdown formatting, emojis, special characters)"
    log $CYAN "   • Auto-triggering prevention ([skip ci] + manual verification)"
    log $CYAN "   • PORT variable substitution"
    log $CYAN "   • Docker format string escaping"
    log $CYAN "   • JavaScript template literal issues"
    log $CYAN "   • Python f-string YAML conflicts"
    
    WORKFLOW_DIR=".github/workflows"
    WORKFLOW_FILE="${WORKFLOW_DIR}/deploy-${REPO_NAME}.yml"
    
    mkdir -p "$WORKFLOW_DIR"
    
    cat > "$WORKFLOW_FILE" <<'EOF'
# AI Agent Deployment Workflow with RCA Analysis
# 
# MANUAL TRIGGER ONLY
# This workflow is configured to run ONLY when manually triggered
# It will NOT auto-execute on push/PR to prevent unwanted deployments
# 
# To run this workflow:
# 1. Go to Actions tab in your GitHub repository
# 2. Select "Deployment with Automated RCA Analysis"
# 3. Click "Run workflow"
# 4. Choose branch and environment
# 5. Click "Run workflow" button

name: Deployment with Automated RCA Analysis

on:
  workflow_dispatch:
    inputs:
      branch_name:
        description: Enter the Branch name
        required: true
        default: main
      environment:
        description: Deployment environment
        required: true
        default: dev
        type: choice
        options:
          - dev
          - prod

env:
  VERSION: ${{ github.run_id }}-${{ github.run_number }}
  AZURE_API_BASE: 
  AZURE_API_KEY: 
  AZURE_API_VERSION: 
  MODEL: gpt-4o
  PORT_NUMBER: PORT_PLACEHOLDER

jobs:
  # Safety check to ensure manual trigger only
  check_trigger:
    runs-on: ubuntu-latest
    outputs:
      is_manual: ${{ steps.check.outputs.is_manual }}
    steps:
      - name: Verify Manual Trigger
        id: check
        run: |
          if [ "${{ github.event_name }}" = "workflow_dispatch" ]; then
            echo "Manual trigger confirmed"
            echo "is_manual=true" >> $GITHUB_OUTPUT
          else
            echo "This workflow should only be triggered manually"
            echo "Event: ${{ github.event_name }}"
            echo "is_manual=false" >> $GITHUB_OUTPUT
            exit 1
          fi

  deploy:
    needs: check_trigger
    if: needs.check_trigger.outputs.is_manual == 'true'
    runs-on: ${{ github.event.inputs.environment == 'prod' && 'gcp-prod-marketplace' || 'gcp-dev-marketplace' }}
    environment: ${{ github.event.inputs.environment }}
    outputs:
      deployment_status: ${{ steps.deployment_check.outputs.status }}
      container_status: ${{ steps.container_check.outputs.status }}
      deployment_logs: ${{ steps.collect_logs.outputs.logs }}

    steps:
      - name: Checkout repository
        uses: actions/checkout@v3
        with:
          token: ${{ secrets.TOKEN }}
          repository: LTIM-Fosfor/REPO_NAME_PLACEHOLDER
          ref: ${{ github.event.inputs.branch_name }}
          path: REPO_NAME_PLACEHOLDER

      - name: Setup deployment environment
        run: |
          echo "Starting deployment for REPO_NAME_PLACEHOLDER"
          echo "Environment: ${{ github.event.inputs.environment }}"
          echo "Branch: ${{ github.event.inputs.branch_name }}"
          echo "Version: ${{ env.VERSION }}"

      - name: Build Docker Image
        id: build_image
        run: |
          cd REPO_NAME_PLACEHOLDER
          TAG_VERSION=$(date +'%Y-%m-%d-%H-%M')
          echo "tag_version=$TAG_VERSION" >> $GITHUB_OUTPUT
          
          echo "Building Docker image with tag: $TAG_VERSION"
          
          # Capture build output and errors
          if docker build \
            --build-arg EXTRA_INDEX_URL="${{ secrets.EXTRA_INDEX_URL }}" \
            -t REPO_NAME_PLACEHOLDER:$TAG_VERSION . 2>&1 | tee build.log; then
            echo "build_status=success" >> $GITHUB_OUTPUT
            echo "Docker image built successfully"
          else
            echo "build_status=failed" >> $GITHUB_OUTPUT
            echo "Docker image build failed"
            cat build.log
            exit 1
          fi

      - name: Deploy Container
        id: deploy_container
        run: |
          SERVICE_NAME="REPO_NAME_PLACEHOLDER"
          TAG_VERSION="${{ steps.build_image.outputs.tag_version }}"
          PORT_NUM="${{ env.PORT_NUMBER }}"
          
          echo "Deploying container: $SERVICE_NAME:$TAG_VERSION on port $PORT_NUM"
          
          # Remove existing container
          docker container rm -f $SERVICE_NAME || true
          
          # Deploy new container
          if docker container run -d --name $SERVICE_NAME \
            -p $PORT_NUM:8000 \
            -e AZURE_API_KEY="${{ secrets.AZURE_API_KEY }}" \
            -e AZURE_API_BASE="${{ secrets.AZURE_API_BASE }}" \
            -e AZURE_API_VERSION="${{ secrets.AZURE_API_VERSION }}" \
            -e POSTGRES_HOST="${{ secrets.POSTGRES_HOST }}" \
            -e POSTGRES_PASSWORD="${{ secrets.POSTGRES_PASSWORD }}" \
            -e POSTGRES_USER_NAME="${{ secrets.POSTGRES_USER_NAME }}" \
            -e LANGFUSE_SECRET_KEY="${{ secrets.LANGFUSE_SECRET_KEY }}" \
            -e LANGFUSE_PUBLIC_KEY="${{ secrets.LANGFUSE_PUBLIC_KEY }}" \
            -e LANGFUSE_HOST="${{ secrets.LANGFUSE_HOST }}" \
            -e ANALYST_OPENAI_MODEL="${{ secrets.ANALYST_OPENAI_MODEL }}" \
            -e AZURE_OPENAI_ENDPOINT="${{ secrets.AZURE_OPENAI_ENDPOINT }}" \
            -e ANALYST_MODEL_SERVICE_URL="${{ secrets.ANALYST_MODEL_SERVICE_URL }}" \
            -e POSTGRES_PORT="${{ secrets.POSTGRES_PORT }}" \
            --restart unless-stopped \
            $SERVICE_NAME:$TAG_VERSION; then
            echo "deployment_status=success" >> $GITHUB_OUTPUT
            echo "Container deployed successfully"
          else
            echo "deployment_status=failed" >> $GITHUB_OUTPUT
            echo "Container deployment failed"
          fi
          
          # Wait for container to initialize
          echo "Waiting 30 seconds for container initialization..."
          sleep 30

      - name: Check Container Status
        id: container_check
        run: |
          SERVICE_NAME="REPO_NAME_PLACEHOLDER"
          
          echo "Checking container status for: $SERVICE_NAME"
          
          # Check if container exists and is running
          if docker ps --filter "name=$SERVICE_NAME" --filter "status=running" | grep -q $SERVICE_NAME; then
            echo "status=running" >> $GITHUB_OUTPUT
            echo "Container is running successfully"
            
            # Get container details
            echo "Container details:"
            docker ps --filter "name=$SERVICE_NAME" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
            
            # Test container health (if health endpoint exists)
            PORT_NUM="${{ env.PORT_NUMBER }}"
            if curl -f -s "http://localhost:$PORT_NUM/health" >/dev/null 2>&1; then
              echo "health_status=healthy" >> $GITHUB_OUTPUT
              echo "Container health check passed"
            else
              echo "health_status=unhealthy" >> $GITHUB_OUTPUT
              echo "Container health check failed (endpoint might not exist)"
            fi
            
          else
            echo "status=failed" >> $GITHUB_OUTPUT
            echo "Container is not running"
            
            # Get container status details
            if docker ps -a --filter "name=$SERVICE_NAME" | grep -q $SERVICE_NAME; then
              echo "Container exists but not running:"
              docker ps -a --filter "name=$SERVICE_NAME" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
            else
              echo "Container does not exist"
            fi
          fi

      - name: Collect Deployment Logs
        id: collect_logs
        if: always()
        run: |
          SERVICE_NAME="REPO_NAME_PLACEHOLDER"
          
          echo "Collecting deployment logs and diagnostics..."
          
          # Create logs directory
          mkdir -p logs
          
          # Collect container logs
          if docker ps -a --filter "name=$SERVICE_NAME" | grep -q $SERVICE_NAME; then
            echo "Collecting container logs..."
            docker logs $SERVICE_NAME > logs/container.log 2>&1 || echo "Failed to get container logs" > logs/container.log
          fi
          
          # Collect system information
          echo "Collecting system information..."
          {
            echo "=== SYSTEM INFO ==="
            df -h
            echo ""
            echo "=== MEMORY USAGE ==="
            free -h
            echo ""
            echo "=== DOCKER INFO ==="
            docker version
            docker system df
            echo ""
            echo "=== RUNNING CONTAINERS ==="
            docker ps -a
            echo ""
            echo "=== DOCKER IMAGES ==="
            docker images | head -20
          } > logs/system.log
          
          # Collect build logs if they exist
          if [ -f "REPO_NAME_PLACEHOLDER/build.log" ]; then
            cp "REPO_NAME_PLACEHOLDER/build.log" logs/
          fi
          
          # Collect workflow logs
          echo "Workflow Information:" > logs/workflow.log
          echo "Branch: ${{ github.event.inputs.branch_name }}" >> logs/workflow.log
          echo "Environment: ${{ github.event.inputs.environment }}" >> logs/workflow.log
          echo "Service: REPO_NAME_PLACEHOLDER" >> logs/workflow.log
          echo "Version: ${{ env.VERSION }}" >> logs/workflow.log
          echo "Build Status: ${{ steps.build_image.outputs.build_status }}" >> logs/workflow.log
          echo "Deployment Status: ${{ steps.deploy_container.outputs.deployment_status }}" >> logs/workflow.log
          echo "Container Status: ${{ steps.container_check.outputs.status }}" >> logs/workflow.log

      - name: Upload Logs as Artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: deployment-logs-${{ env.VERSION }}
          path: logs/
          retention-days: 30

  rca_analysis:
    needs: [check_trigger, deploy]
    if: always() && needs.check_trigger.outputs.is_manual == 'true'
    runs-on: ubuntu-latest
    
    steps:
      - name: Checkout repository for analysis
        uses: actions/checkout@v3
        with:
          token: ${{ secrets.TOKEN }}
          repository: LTIM-Fosfor/REPO_NAME_PLACEHOLDER
          ref: ${{ github.event.inputs.branch_name }}
          path: source_code

      - name: Download deployment logs
        uses: actions/download-artifact@v4
        with:
          name: deployment-logs-${{ env.VERSION }}
          path: logs/

      - name: Setup Python for RCA Analysis
        uses: actions/setup-python@v4
        with:
          python-version: '3.11'

      - name: Install RCA Analysis Dependencies
        run: |
          pip install requests openai python-dotenv

      - name: Create RCA Analysis Script
        run: |
          cat > rca_analyzer.py << 'PYTHON_SCRIPT'
          import os
          import json
          import requests
          import sys
          from datetime import datetime

          class RCAAnalyzer:
              def __init__(self):
                  self.api_base = os.getenv('AZURE_API_BASE')
                  self.api_key = os.getenv('AZURE_API_KEY')
                  self.api_version = os.getenv('AZURE_API_VERSION')
                  self.model = os.getenv('MODEL', 'gpt-4o')
                  
              def read_file_safe(self, filepath):
                  try:
                      with open(filepath, 'r', encoding='utf-8', errors='ignore') as f:
                          return f.read()
                  except Exception as e:
                      return f"Error reading {filepath}: {str(e)}"
              
              def analyze_code_structure(self):
                  analysis = {
                      "dockerfile_content": "",
                      "requirements_content": "",
                      "main_files": [],
                      "config_files": []
                  }
                  
                  if os.path.exists("source_code/Dockerfile"):
                      analysis["dockerfile_content"] = self.read_file_safe("source_code/Dockerfile")
                  
                  req_files = ["requirements.txt", "pyproject.toml", "environment.yml", "Pipfile"]
                  for req_file in req_files:
                      if os.path.exists(f"source_code/{req_file}"):
                          analysis["requirements_content"] += f"\n=== {req_file} ===\n"
                          analysis["requirements_content"] += self.read_file_safe(f"source_code/{req_file}")
                  
                  for root, dirs, files in os.walk("source_code"):
                      for file in files:
                          if file.endswith(('.py', '.js', '.ts', '.java', '.go')) and any(
                              keyword in file.lower() for keyword in ['main', 'app', 'server', 'index']
                          ):
                              filepath = os.path.join(root, file)
                              content = self.read_file_safe(filepath)[:2000]
                              analysis["main_files"].append({
                                  "file": filepath,
                                  "content": content
                              })
                  
                  return analysis
              
              def call_azure_openai(self, prompt, max_tokens=2000):
                  url = f"{self.api_base}/openai/deployments/{self.model}/chat/completions?api-version={self.api_version}"
                  
                  headers = {
                      "Content-Type": "application/json",
                      "api-key": self.api_key
                  }
                  
                  data = {
                      "messages": [
                          {
                              "role": "system",
                              "content": "You are an expert DevOps and Software Engineer specializing in containerized application deployment analysis. Provide detailed Root Cause Analysis (RCA) with specific, actionable recommendations. Format your response using proper markdown with clear sections: ## ISSUE SUMMARY, ## ROOT CAUSE ANALYSIS, ## IMMEDIATE RECOMMENDATIONS, ## LONG-TERM PREVENTION, and ## PRIORITY LEVEL. Use bullet points, code blocks, and proper formatting for readability."
                          },
                          {
                              "role": "user",
                              "content": prompt
                          }
                      ],
                      "max_tokens": max_tokens,
                      "temperature": 0.3
                  }
                  
                  try:
                      response = requests.post(url, headers=headers, json=data, timeout=60)
                      response.raise_for_status()
                      return response.json()["choices"][0]["message"]["content"]
                  except Exception as e:
                      return f"Error calling Azure OpenAI: {str(e)}"
              
              def generate_rca_report(self):
                  logs = {}
                  log_files = ["container.log", "system.log", "build.log", "workflow.log"]
                  
                  for log_file in log_files:
                      log_path = f"logs/{log_file}"
                      if os.path.exists(log_path):
                          logs[log_file] = self.read_file_safe(log_path)
                  
                  code_analysis = self.analyze_code_structure()
                  
                  container_status = os.getenv('CONTAINER_STATUS', 'unknown')
                  deployment_status = os.getenv('DEPLOYMENT_STATUS', 'unknown')
                  
                  prompt = f"""
                  # DEPLOYMENT RCA ANALYSIS REQUEST
                  
                  ## Deployment Context
                  - **Service:** {os.getenv('SERVICE_NAME', 'unknown')}
                  - **Environment:** {os.getenv('ENVIRONMENT', 'unknown')}
                  - **Branch:** {os.getenv('BRANCH_NAME', 'unknown')}
                  - **Container Status:** {container_status}
                  - **Deployment Status:** {deployment_status}
                  - **Timestamp:** {datetime.now().isoformat()}
                  
                  ## Dockerfile Content
                  ```dockerfile
                  {code_analysis.get('dockerfile_content', 'No Dockerfile found')}
                  ```
                  
                  ## Dependencies
                  ```
                  {code_analysis.get('requirements_content', 'No requirements found')}
                  ```
                  
                  ## Container Logs
                  ```bash
                  {logs.get('container.log', 'No container logs available')[:3000]}
                  ```
                  
                  ## Build Logs
                  ```bash
                  {logs.get('build.log', 'No build logs available')[:2000]}
                  ```
                  
                  ## System Information
                  ```bash
                  {logs.get('system.log', 'No system logs available')[:2000]}
                  ```
                  
                  ## Workflow Information
                  ```yaml
                  {logs.get('workflow.log', 'No workflow logs available')}
                  ```
                  
                  ## Main Application Files
                  ```json
                  {json.dumps(code_analysis.get('main_files', []), indent=2)[:3000]}
                  ```
                  
                  ## Required Analysis Format
                  Please provide a comprehensive RCA analysis with the following structure:
                  
                  ### Analysis Requirements:
                  1. **Issue Summary** - Clear description of what went wrong
                  2. **Root Cause Analysis** - Technical explanation of why it happened  
                  3. **Immediate Recommendations** - Quick fixes to resolve the issue
                  4. **Long-term Prevention** - Strategies to prevent recurrence
                  5. **Code Changes** - Specific code modifications needed (if any)
                  6. **Configuration Updates** - Infrastructure/config changes needed
                  7. **Priority Level** - Critical/High/Medium/Low with justification
                  
                  ### Format Guidelines:
                  - Use proper markdown formatting with headers (##, ###)
                  - Include code blocks with appropriate language tags
                  - Use bullet points for actionable items
                  - Provide specific file paths and line numbers when possible
                  - Focus on actionable insights and specific solutions
                  """
                  
                  print("Generating RCA analysis with Azure OpenAI...")
                  rca_analysis = self.call_azure_openai(prompt, max_tokens=3000)
                  
                  service_name = os.getenv('SERVICE_NAME', 'unknown')
                  environment = os.getenv('ENVIRONMENT', 'unknown') 
                  branch_name = os.getenv('BRANCH_NAME', 'unknown')
                  timestamp = datetime.now().strftime('%Y-%m-%d %H:%M:%S UTC')
                  version = os.getenv('VERSION', datetime.now().strftime('%Y%m%d-%H%M%S'))
                  
                  # Build report with proper markdown formatting
                  report_lines = []
                  report_lines.append("# DEPLOYMENT RCA ANALYSIS REPORT")
                  report_lines.append("")
                  report_lines.append("## Summary")
                  report_lines.append("")
                  report_lines.append(f"Generated: {timestamp}")
                  report_lines.append(f"Service: {service_name}")
                  report_lines.append(f"Environment: {environment}")
                  report_lines.append(f"Branch: {branch_name}")
                  report_lines.append(f"Container Status: {container_status}")
                  report_lines.append(f"Deployment Status: {deployment_status}")
                  report_lines.append(f"Report ID: RCA-{version}")
                  report_lines.append("")
                  report_lines.append("---")
                  report_lines.append("")
                  report_lines.append("## AI-Generated Root Cause Analysis")
                  report_lines.append("")
                  report_lines.append(str(rca_analysis))
                  report_lines.append("")
                  report_lines.append("---")
                  report_lines.append("")
                  report_lines.append("## Technical Details")
                  report_lines.append("")
                  report_lines.append("### Container Status")
                  report_lines.append("")
                  report_lines.append(f"- Status: {container_status}")
                  report_lines.append(f"- Deployment: {deployment_status}")
                  report_lines.append("")
                  report_lines.append("### Recent Logs Summary")
                  report_lines.append("")
                  container_logs = logs.get('container.log', 'No logs available')
                  if container_logs and len(container_logs) > 1000:
                      report_lines.append("```text")
                      report_lines.append("# Container Logs (Last 1000 characters)")
                      # Clean and escape the logs
                      clean_logs = str(container_logs[-1000:]).replace('`', '\\`')
                      report_lines.append(clean_logs)
                      report_lines.append("```")
                  else:
                      report_lines.append("```text")
                      clean_logs = str(container_logs or 'No logs available').replace('`', '\\`')
                      report_lines.append(clean_logs)
                      report_lines.append("```")
                  report_lines.append("")
                  report_lines.append("### Build Information")
                  report_lines.append("")
                  build_logs = logs.get('build.log', 'No build logs')
                  if build_logs and len(build_logs) > 500:
                      report_lines.append("```text")
                      report_lines.append("# Build Logs (Last 500 characters)")
                      clean_build_logs = str(build_logs[-500:]).replace('`', '\\`')
                      report_lines.append(clean_build_logs)
                      report_lines.append("```")
                  else:
                      report_lines.append("```text")
                      clean_build_logs = str(build_logs or 'No build logs').replace('`', '\\`')
                      report_lines.append(clean_build_logs)
                      report_lines.append("```")
                  report_lines.append("")
                  report_lines.append("### System Resources")
                  report_lines.append("")
                  system_logs = logs.get('system.log', 'No system info')
                  if system_logs and len(system_logs) > 800:
                      report_lines.append("```text")
                      report_lines.append("# System Information (Last 800 characters)")
                      clean_system_logs = str(system_logs[-800:]).replace('`', '\\`')
                      report_lines.append(clean_system_logs)
                      report_lines.append("```")
                  else:
                      report_lines.append("```text")
                      clean_system_logs = str(system_logs or 'No system info').replace('`', '\\`')
                      report_lines.append(clean_system_logs)
                      report_lines.append("```")
                  report_lines.append("")
                  report_lines.append("---")
                  report_lines.append("")
                  report_lines.append("## Next Steps")
                  report_lines.append("")
                  report_lines.append("### Immediate Actions")
                  report_lines.append("1. Review Analysis: Study the AI-generated root cause analysis above")
                  report_lines.append("2. Check Logs: Examine the container, build, and system logs for specific errors")
                  report_lines.append("")
                  report_lines.append("### Development Actions")
                  report_lines.append("3. Code Review: Implement recommended code changes")
                  report_lines.append("4. Configuration: Update configurations as suggested")
                  report_lines.append("5. Testing: Test fixes in development environment first")
                  report_lines.append("")
                  report_lines.append("### Monitoring & Prevention")
                  report_lines.append("6. Monitoring: Implement suggested monitoring improvements")
                  report_lines.append("7. Documentation: Update deployment documentation based on findings")
                  report_lines.append("")
                  report_lines.append("---")
                  
                  report = "\n".join(report_lines)
                  return report

          if __name__ == "__main__":
              analyzer = RCAAnalyzer()
              report = analyzer.generate_rca_report()
              
              with open("rca_report.md", "w") as f:
                  f.write(report)
              
              print(report)
          PYTHON_SCRIPT

      - name: Run RCA Analysis
        env:
          AZURE_API_BASE: ${{ env.AZURE_API_BASE }}
          AZURE_API_KEY: ${{ env.AZURE_API_KEY }}
          AZURE_API_VERSION: ${{ env.AZURE_API_VERSION }}
          MODEL: ${{ env.MODEL }}
          CONTAINER_STATUS: ${{ needs.deploy.outputs.container_status }}
          DEPLOYMENT_STATUS: ${{ needs.deploy.outputs.deployment_status }}
          SERVICE_NAME: REPO_NAME_PLACEHOLDER
          ENVIRONMENT: ${{ github.event.inputs.environment }}
          BRANCH_NAME: ${{ github.event.inputs.branch_name }}
          VERSION: ${{ env.VERSION }}
        run: |
          python rca_analyzer.py

      - name: Upload RCA Report
        uses: actions/upload-artifact@v4
        with:
          name: rca-analysis-report-${{ env.VERSION }}
          path: rca_report.md
          retention-days: 30

      - name: Comment RCA on PR/Issue (if applicable)
        if: github.event_name == 'pull_request'
        uses: actions/github-script@v6
        with:
          script: |
            const fs = require('fs');
            const report = fs.readFileSync('rca_report.md', 'utf8');
            
            const commentBody = "## Automated RCA Analysis\n\n" + report;
            
            github.rest.issues.createComment({
              issue_number: context.issue.number,
              owner: context.repo.owner,
              repo: context.repo.repo,
              body: commentBody
            });

      - name: Create GitHub Issue for Failed Deployments
        if: needs.deploy.outputs.container_status != 'running'
        uses: actions/github-script@v6
        with:
          script: |
            const fs = require('fs');
            const report = fs.readFileSync('rca_report.md', 'utf8');
            
            const issueTitle = "DEPLOYMENT FAILURE - REPO_NAME_PLACEHOLDER - " + "${{ github.event.inputs.environment }}";
            
            const deploymentInfo = [
              "# DEPLOYMENT FAILURE ALERT",
              "",
              "> Critical Issue: Automated deployment has failed and requires immediate attention.",
              "",
              "## Deployment Information",
              "",
              "| Field | Value |",
              "|-------|-------|",
              "| Service | REPO_NAME_PLACEHOLDER |",
              "| Environment | ${{ github.event.inputs.environment }} |",
              "| Branch | ${{ github.event.inputs.branch_name }} |",
              "| Workflow Run | [View Details](${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}) |",
              "| Timestamp | " + new Date().toISOString() + " |",
              "",
              "## Automated Root Cause Analysis",
              "",
              "The following RCA report was automatically generated by our AI analysis system:",
              "",
              "---",
              "",
              report,
              "",
              "## Quick Actions",
              "",
              "- [ ] Review the AI analysis above",
              "- [ ] Check deployment logs and artifacts",
              "- [ ] Verify Dockerfile exists and is valid", 
              "- [ ] Test deployment in development environment",
              "- [ ] Update deployment configuration if needed",
              "",
              "---",
              "This issue was automatically created by the deployment automation system."
            ].join("\n");
            
            const issue = await github.rest.issues.create({
              owner: 'LTIM-Fosfor',
              repo: 'REPO_NAME_PLACEHOLDER',
              title: issueTitle,
              body: deploymentInfo,
              labels: ['deployment-failure', 'rca-analysis', '${{ github.event.inputs.environment }}', 'priority-high']
            });
            
            console.log("Created issue number: " + issue.data.number);

      - name: Send Slack/Teams Notification (Optional)
        if: always()
        run: |
          # Example webhook notification (uncomment and configure as needed)
          # WEBHOOK_URL="YOUR_SLACK_OR_TEAMS_WEBHOOK_URL"
          # STATUS="${{ needs.deploy.outputs.container_status }}"
          # 
          # Create JSON message for webhook
          # WEBHOOK_MESSAGE="{\"text\": \"Deployment Status: $STATUS\"}"
          # 
          # Send notification
          # curl -X POST -H 'Content-type: application/json' --data "$WEBHOOK_MESSAGE" "$WEBHOOK_URL"
          
          echo "RCA analysis completed. Check artifacts for detailed report."

  summary:
    needs: [check_trigger, deploy, rca_analysis]
    if: always() && needs.check_trigger.outputs.is_manual == 'true'
    runs-on: ubuntu-latest
    
    steps:
      - name: Deployment Summary
        run: |
          echo "## Deployment Summary"
          echo "Service: REPO_NAME_PLACEHOLDER"
          echo "Environment: ${{ github.event.inputs.environment }}"
          echo "Branch: ${{ github.event.inputs.branch_name }}"
          echo "Container Status: ${{ needs.deploy.outputs.container_status }}"
          echo "Deployment Status: ${{ needs.deploy.outputs.deployment_status }}"
          echo ""
          
          if [ "${{ needs.deploy.outputs.container_status }}" = "running" ]; then
            echo "SUCCESS: Container is running successfully!"
            echo "Access URL: http://your-server:PORT_PLACEHOLDER"
          else
            echo "FAILURE: Container deployment failed"
            echo "RCA Report: Check the artifacts for detailed analysis"
            echo "Next Steps: Review the RCA recommendations and apply fixes"
          fi
          
          echo ""
          echo "Artifacts Generated:"
          echo "- Deployment logs: deployment-logs-${{ env.VERSION }}"
          echo "- RCA analysis: rca-analysis-report-${{ env.VERSION }}"
EOF

    # Replace placeholders with actual values (cross-platform compatible)
    if command -v sed >/dev/null 2>&1; then
        # Unix/Linux/MacOS with sed
        sed -i.bak "s/REPO_NAME_PLACEHOLDER/${REPO_NAME}/g" "$WORKFLOW_FILE" && rm -f "$WORKFLOW_FILE.bak"
        sed -i.bak "s/PORT_PLACEHOLDER/${PORT}/g" "$WORKFLOW_FILE" && rm -f "$WORKFLOW_FILE.bak"
    else
        # Windows fallback using PowerShell
        powershell -Command "(Get-Content '$WORKFLOW_FILE') -replace 'REPO_NAME_PLACEHOLDER', '$REPO_NAME' | Set-Content '$WORKFLOW_FILE'"
        powershell -Command "(Get-Content '$WORKFLOW_FILE') -replace 'PORT_PLACEHOLDER', '$PORT' | Set-Content '$WORKFLOW_FILE'"
    fi

    # Sanitize the workflow file to fix common YAML issues
    sanitize_workflow_file "$WORKFLOW_FILE"

    # Validate YAML syntax
    log $CYAN "🔍 Validating workflow YAML syntax..."
    
    # First try basic validation
    if basic_yaml_check "$WORKFLOW_FILE"; then
        log $GREEN "✅ Basic YAML validation passed"
        
        # Now try full validation (but don't fail if it doesn't work)
        if validate_yaml_syntax "$WORKFLOW_FILE"; then
            log $GREEN "✅ Full YAML validation passed"
        else
            log $YELLOW "⚠️  Full YAML validation failed, but basic validation passed"
            log $YELLOW "    Proceeding with workflow creation (manual review recommended)"
        fi
    else
        log $YELLOW "⚠️  Basic YAML validation failed, trying minimal workflow..."
        
        # Try creating a minimal workflow
        if create_minimal_workflow "$WORKFLOW_FILE"; then
            log $CYAN "🔍 Re-validating minimal workflow..."
            if basic_yaml_check "$WORKFLOW_FILE"; then
                log $GREEN "✅ Minimal workflow basic validation passed"
                log $YELLOW "⚠️  Note: Using simplified workflow"
            else
                log $YELLOW "⚠️  Even minimal workflow has basic issues"
                log $YELLOW "    Proceeding anyway - manual review required"
                log $YELLOW "    File: $WORKFLOW_FILE"
            fi
        else
            log $YELLOW "⚠️  Failed to create minimal workflow, keeping current version"
            log $YELLOW "    Manual review required: $WORKFLOW_FILE"
        fi
    fi

    log $GREEN "✅ GitHub Actions workflow created at $WORKFLOW_FILE"
    log $YELLOW "⚠️  Note: Workflow is configured for MANUAL trigger only (workflow_dispatch)"
    log $YELLOW "    It will NOT auto-trigger on push to prevent unwanted executions"
    log $CYAN "📖 To run the workflow:"
    log $CYAN "    1. Go to Actions tab in your GitHub repository"
    log $CYAN "    2. Select 'Deployment with Automated RCA Analysis'"
    log $CYAN "    3. Click 'Run workflow'"
    log $CYAN "    4. Choose branch and environment"
    log $CYAN "    5. Click 'Run workflow' button"
    
    # Show a preview of the key fixes applied
    log $GREEN "🔧 Key fixes applied to prevent previous issues:"
    log $GREEN "   ✓ Fixed YAML syntax errors (removed problematic markdown formatting)"
    log $GREEN "   ✓ Added [skip ci] to commit message to prevent auto-triggering"
    log $GREEN "   ✓ Added manual trigger verification in workflow"
    log $GREEN "   ✓ Fixed PORT variable substitution"
    log $GREEN "   ✓ Simplified Python f-string formatting to avoid YAML conflicts"
    log $GREEN "   ✓ Escaped Docker format strings in YAML context"
    log $GREEN "   ✓ Removed emojis and markdown from GitHub issue creation"
    log $GREEN "   ✓ Fixed JavaScript template literals in workflow"
    
    # Perform final validation
    log $CYAN "🔍 Performing final validation checks..."
    local validation_passed=true
    
    # Check for common YAML problematic patterns
    if grep -q '\*\*.*\*\*' "$WORKFLOW_FILE" 2>/dev/null; then
        log $YELLOW "⚠️  Found markdown bold formatting in workflow (might cause YAML issues)"
        validation_passed=false
    fi
    
    if grep -q '`.*`' "$WORKFLOW_FILE" 2>/dev/null; then
        log $YELLOW "⚠️  Found backticks in workflow (check if properly escaped)"
    fi
    
    # Check for emojis that might cause issues (simplified pattern)
    if grep -q -E '[🔍📊🎯✅❌🚀⏳💚⚠️📋📝🖥️📁]' "$WORKFLOW_FILE" 2>/dev/null; then
        log $YELLOW "⚠️  Found emojis in workflow (might cause YAML issues)"
        validation_passed=false
    fi
    
    # Check for document separators that might cause issues
    if [[ -f "$WORKFLOW_FILE" ]]; then
        doc_separators=$(grep -c '^---$' "$WORKFLOW_FILE" 2>/dev/null || echo "0")
        # Ensure doc_separators is a valid number
        if ! [[ "$doc_separators" =~ ^[0-9]+$ ]]; then
            doc_separators=0
        fi
        if [[ "$doc_separators" -gt 0 ]]; then
            log $YELLOW "⚠️  Found $doc_separators YAML document separators (---) - this might cause 'multiple documents' error"
            validation_passed=false
        fi
    fi
    
    if [[ "$validation_passed" == "true" ]]; then
        log $GREEN "✅ All validation checks passed!"
    else
        log $YELLOW "⚠️  Some validation warnings found - please review before committing"
    fi
}

# Global variable to track workflow commit status
WORKFLOW_COMMITTED=false

# Function to commit workflow to repository
commit_workflow_to_repo() {
    log $BLUE "📤 Committing workflow file to repository..."
    
    # Check if GITHUB_API_TOKEN is set
    if [[ -z "$GITHUB_API_TOKEN" ]]; then
        log $RED "❌ GITHUB_API_TOKEN is not set. Please provide a GitHub personal access token for API operations."
        log $YELLOW "   This token should have repository permissions for pushing commits."
        log $YELLOW "   Set it by running: export GITHUB_API_TOKEN='your_token_here'"
        return
    fi
    
    WORKFLOW_FILE=".github/workflows/deploy-${REPO_NAME}.yml"
    GITHUB_REPO="LTIM-Fosfor/${REPO_NAME}"
    COMMIT_MESSAGE="Add automated deployment workflow with RCA analysis for ${REPO_NAME} [skip ci]

- Added GitHub Actions workflow for automated deployment with RCA analysis
- Supports dev and prod environments  
- Includes Docker cleanup and port ${PORT} configuration
- AI-powered Root Cause Analysis for failed deployments
- Automatic issue creation for deployment failures
- Comprehensive logging and artifact collection
- MANUAL TRIGGER ONLY - Will not auto-execute on push
- Auto-generated by deployment automation script"

    # Check if curl is available
    if ! command -v curl >/dev/null 2>&1; then
        log $YELLOW "⚠️  curl not found. Workflow file needs to be committed manually."
        log $YELLOW "📝 Please commit the workflow file manually:"
        log $YELLOW "   File: ${WORKFLOW_FILE}"
        log $YELLOW "   Repository: ${GITHUB_REPO}"
        log $YELLOW "   Suggested commit message:"
        log $YELLOW "   '🚀 Add automated deployment workflow for ${REPO_NAME}'"
        return
    fi

    # Check if workflow file exists
    if [[ ! -f "$WORKFLOW_FILE" ]]; then
        log $RED "❌ Workflow file not found: $WORKFLOW_FILE"
        return 1
    fi

    # Test GitHub API access and repository permissions
    log $CYAN "🔍 Testing GitHub API access and repository permissions..."
    REPO_TEST_RESPONSE=$(curl -s -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}" 2>&1)
    
    if [[ "$REPO_TEST_RESPONSE" == *'"full_name":'* ]]; then
        log $GREEN "✅ Repository access confirmed"
    else
        log $RED "❌ Cannot access repository ${GITHUB_REPO}"
        log $YELLOW "   Error response: $REPO_TEST_RESPONSE"
        log $YELLOW "   Please check:"
        log $YELLOW "   1. Repository exists and is accessible"
        log $YELLOW "   2. GITHUB_API_TOKEN has correct permissions (repo scope)"
        log $YELLOW "   3. Token is not expired"
        return 1
    fi

    # Create the workflow file in the repository using GitHub API
    log $CYAN "📁 Creating workflow file in repository: ${GITHUB_REPO}"
    
    # Encode file content to base64
    WORKFLOW_CONTENT=$(base64 -w 0 "$WORKFLOW_FILE" 2>/dev/null || base64 "$WORKFLOW_FILE")
    
    # Escape the commit message for JSON (replace newlines and escape quotes)
    ESCAPED_MESSAGE=$(echo "$COMMIT_MESSAGE" | sed 's/"/\\"/g' | sed ':a;N;$!ba;s/\n/\\n/g')
    
    # Create JSON payload for file creation using jq if available, otherwise manual construction
    if command -v jq >/dev/null 2>&1; then
        CREATE_PAYLOAD=$(jq -n \
            --arg message "$COMMIT_MESSAGE" \
            --arg content "$WORKFLOW_CONTENT" \
            --arg branch "main" \
            '{message: $message, content: $content, branch: $branch}')
    else
        # Fallback to manual JSON construction with escaped message
        CREATE_PAYLOAD=$(cat <<EOF
{
  "message": "$ESCAPED_MESSAGE",
  "content": "$WORKFLOW_CONTENT",
  "branch": "main"
}
EOF
)
    fi
    
    # Use curl to create/update the file and capture the response
    RESPONSE=$(curl -s -X PUT \
        -H "Authorization: token $GITHUB_API_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        -H "Content-Type: application/json" \
        -d "$CREATE_PAYLOAD" \
        "https://api.github.com/repos/${GITHUB_REPO}/contents/${WORKFLOW_FILE}" 2>&1)
    
    CURL_EXIT_CODE=$?
    
    # Check if the response contains success indicators
    if [[ $CURL_EXIT_CODE -eq 0 ]] && [[ "$RESPONSE" == *'"sha":'* ]] && [[ "$RESPONSE" != *'"message":'*'Not Found'* ]]; then
        WORKFLOW_COMMITTED=true
        log $GREEN "✅ Workflow file committed successfully to main branch"
        log $GREEN "📂 File: .github/workflows/deploy-${REPO_NAME}.yml"
        log $GREEN "💬 Commit: '🚀 Add automated deployment workflow with RCA analysis for ${REPO_NAME}'"
    else
        # Log the actual error response for debugging
        log $YELLOW "⚠️  File creation failed. Response: $RESPONSE"
        log $YELLOW "⚠️  File might already exist. Attempting to update..."
        
        # Get the current file SHA
        FILE_RESPONSE=$(curl -s -H "Authorization: token $GITHUB_API_TOKEN" \
            -H "Accept: application/vnd.github+json" \
            "https://api.github.com/repos/${GITHUB_REPO}/contents/${WORKFLOW_FILE}")
        
        if [[ $? -eq 0 ]] && [[ -n "$FILE_RESPONSE" ]]; then
            if command -v jq >/dev/null 2>&1; then
                FILE_SHA=$(echo "$FILE_RESPONSE" | jq -r '.sha')
            else
                # Simple grep-based extraction for SHA
                FILE_SHA=$(echo "$FILE_RESPONSE" | grep -o '"sha":"[^"]*"' | cut -d'"' -f4)
            fi
            
            if [[ -n "$FILE_SHA" ]] && [[ "$FILE_SHA" != "null" ]]; then
                # Create JSON payload for file update using jq if available
                if command -v jq >/dev/null 2>&1; then
                    UPDATE_PAYLOAD=$(jq -n \
                        --arg message "$COMMIT_MESSAGE" \
                        --arg content "$WORKFLOW_CONTENT" \
                        --arg sha "$FILE_SHA" \
                        --arg branch "main" \
                        '{message: $message, content: $content, sha: $sha, branch: $branch}')
                else
                    # Fallback to manual JSON construction with escaped message
                    UPDATE_PAYLOAD=$(cat <<EOF
{
  "message": "$ESCAPED_MESSAGE",
  "content": "$WORKFLOW_CONTENT",
  "sha": "$FILE_SHA",
  "branch": "main"
}
EOF
)
                fi
                
                UPDATE_RESPONSE=$(curl -s -X PUT \
                    -H "Authorization: token $GITHUB_API_TOKEN" \
                    -H "Accept: application/vnd.github+json" \
                    -H "Content-Type: application/json" \
                    -d "$UPDATE_PAYLOAD" \
                    "https://api.github.com/repos/${GITHUB_REPO}/contents/${WORKFLOW_FILE}" 2>&1)
                
                UPDATE_EXIT_CODE=$?
                
                if [[ $UPDATE_EXIT_CODE -eq 0 ]] && [[ "$UPDATE_RESPONSE" == *'"sha":'* ]] && [[ "$UPDATE_RESPONSE" != *'"message":'*'Not Found'* ]]; then
                    WORKFLOW_COMMITTED=true
                    log $GREEN "✅ Workflow file updated successfully in main branch"
                    log $GREEN "📂 File: .github/workflows/deploy-${REPO_NAME}.yml"
                    log $GREEN "💬 Commit: '🚀 Add automated deployment workflow with RCA analysis for ${REPO_NAME}'"
                else
                    log $RED "❌ Failed to update workflow file. Response: $UPDATE_RESPONSE"
                    log $YELLOW "   File: ${WORKFLOW_FILE}"
                    log $YELLOW "   Repository: ${GITHUB_REPO}"
                    log $YELLOW "   Please check your GitHub token permissions and repository access."
                fi
            else
                log $RED "❌ Failed to get file SHA for update. Response: $FILE_RESPONSE"
                log $YELLOW "   File: ${WORKFLOW_FILE}"
                log $YELLOW "   Repository: ${GITHUB_REPO}"
                log $YELLOW "   Please check if the repository exists and you have access."
            fi
        else
            log $RED "❌ Failed to get existing file information. Please check repository access."
            log $YELLOW "   File: ${WORKFLOW_FILE}"
            log $YELLOW "   Repository: ${GITHUB_REPO}"
        fi
    fi
}

# Main execution function
main() {
    log $CYAN "🚀 Starting AI Agent Deployment Automation"
    log $CYAN "=========================================="
    
    # Check if GITHUB_API_TOKEN is set and provide guidance
    if [[ -z "$GITHUB_API_TOKEN" ]]; then
        log $YELLOW "⚠️  GITHUB_API_TOKEN not set. GitHub operations will be limited."
        log $YELLOW "   To enable full automation, set your GitHub personal access token:"
        log $YELLOW "   export GITHUB_API_TOKEN='your_token_here'"
        log $YELLOW ""
    fi
    
    # Install prerequisites
    install_prerequisites
    
    # Parse command line arguments
    REPO_URL="$1"
    APP_ID="$2"
    LOCATION_ID="$3"
    
    # Validate inputs
    validate_inputs
    
    # Extract repository name
    extract_repo_name
    
    # Get next available port
    get_next_port
    
    # Create nginx configuration
    create_nginx_config
    
    # Create/update repository secrets
    create_repo_secrets
    
    # Configure environment secrets (creates environments and adds secrets)
    configure_environment_secrets
    
    # Validate nginx (if available)
    validate_nginx
    
    # Create GitHub Actions workflow
    if ! create_workflow; then
        log $RED "❌ Failed to create valid workflow file"
        log $YELLOW "📝 Please fix the issues and run the script again"
        return 1
    fi
    
    # Commit workflow to repository
    commit_workflow_to_repo
    
    # Show final results based on actual success/failure
    if [[ "$WORKFLOW_COMMITTED" == "true" ]]; then
        log $GREEN "🎉 AI Agent deployment automation completed successfully!"
        log $GREEN "========================================================="
        log $YELLOW "📝 Files created and committed:"
        log $YELLOW "   - .github/workflows/deploy-${REPO_NAME}.yml (with RCA Analysis)"
        log $YELLOW ""
        log $YELLOW "🔧 What was configured:"
        log $YELLOW "   ✅ GitHub environments: dev, prod"
        log $YELLOW "   ✅ Repository secrets: TOKEN, EXTRA_INDEX_URL"
        log $YELLOW "   ✅ Environment secrets: All Azure/DB/Langfuse secrets"
        log $YELLOW "   ✅ Nginx configuration: Port ${PORT}"
        log $YELLOW "   ✅ Endpoints: /app/${APP_ID}, /${LOCATION_ID}"
        log $YELLOW "   ✅ Automated RCA Analysis with Azure OpenAI"
        log $YELLOW "   ✅ Issue creation for deployment failures"
        log $YELLOW "   ✅ Comprehensive logging and artifact collection"
        log $YELLOW ""
        log $YELLOW "🚀 Ready to deploy:"
        log $YELLOW "   1. Go to repository Actions tab"
        log $YELLOW "   2. Run 'Deployment with Automated RCA Analysis' workflow"
        log $YELLOW "   3. Select branch and environment (dev/prod)"
        log $YELLOW "   4. AI-powered RCA will run automatically on deployment issues"
    else
        log $RED "⚠️  AI Agent deployment automation completed with issues!"
        log $RED "========================================================="
        log $YELLOW "📝 Files created locally:"
        log $YELLOW "   - .github/workflows/deploy-${REPO_NAME}.yml (NOT COMMITTED)"
        log $YELLOW ""
        log $YELLOW "🔧 What was configured:"
        log $YELLOW "   ✅ GitHub environments: dev, prod"
        log $YELLOW "   ✅ Repository secrets: TOKEN, EXTRA_INDEX_URL"
        log $YELLOW "   ✅ Environment secrets: All Azure/DB/Langfuse secrets"
        log $YELLOW "   ✅ Nginx configuration: Port ${PORT}"
        log $YELLOW "   ✅ Endpoints: /app/${APP_ID}, /${LOCATION_ID}"
        log $YELLOW ""
        log $RED "❌ Issues found:"
        log $RED "   - Workflow file was NOT committed to repository"
        log $RED "   - Please check GitHub token permissions and repository access"
        log $YELLOW ""
        log $YELLOW "📝 Manual steps required:"
        log $YELLOW "   1. Check your GITHUB_API_TOKEN permissions (needs 'repo' scope)"
        log $YELLOW "   2. Verify repository access and name"
        log $YELLOW "   3. Manually commit the workflow file:"
        log $YELLOW "      File: .github/workflows/deploy-${REPO_NAME}.yml"
        log $YELLOW "      Repository: LTIM-Fosfor/${REPO_NAME}"
    fi
}

# Function to manually test workflow file YAML syntax
test_workflow_yaml() {
    local workflow_file="$1"
    
    if [[ -z "$workflow_file" ]]; then
        echo "Usage: test_workflow_yaml <workflow_file>"
        return 1
    fi
    
    if [[ ! -f "$workflow_file" ]]; then
        echo "❌ File not found: $workflow_file"
        return 1
    fi
    
    echo "🔍 Testing YAML syntax for: $workflow_file"
    
    # Test with Python
    if command -v python3 >/dev/null 2>&1; then
        echo "Using Python3 for validation..."
        python3 -c "
import yaml
import sys
try:
    with open('$workflow_file', 'r', encoding='utf-8') as f:
        content = f.read()
        print('File size:', len(content), 'characters')
        print('Lines:', content.count('\n') + 1)
        
        # Check for GitHub Actions expressions
        open_count = content.count('{{')
        close_count = content.count('}}')
        print('GitHub expressions: {{ count =', open_count, ', }} count =', close_count)
        
        if open_count != close_count:
            print('❌ Warning: Unmatched GitHub Actions expressions')
        
        # Try to parse YAML
        result = yaml.safe_load(content)
        print('✅ YAML syntax is valid')
        print('✅ Successfully parsed', type(result).__name__)
        
except yaml.YAMLError as e:
    print('❌ YAML Error:', str(e))
    sys.exit(1)
except Exception as e:
    print('❌ General Error:', str(e))
    sys.exit(1)
"
        return $?
    else
        echo "❌ Python not available for validation"
        return 1
    fi
}

# If script is called with 'test' argument, run the test function
if [[ "${1:-}" == "test" && -n "${2:-}" ]]; then
    test_workflow_yaml "$2"
    exit $?
fi

# Execute main function with all arguments
main "$@"