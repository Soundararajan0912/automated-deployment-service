"""
Flask service for AI Agents Deployment Automation
Provides REST API endpoints to trigger deployment scripts
"""

import os
import subprocess
import logging
from datetime import datetime
from flask import Flask, request, jsonify
from flask_cors import CORS
import threading
import uuid

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(name)s - %(levelname)s - %(message)s',
    handlers=[
        logging.FileHandler('deployment_service.log'),
        logging.StreamHandler()
    ]
)
logger = logging.getLogger(__name__)

app = Flask(__name__)
CORS(app)

# Store deployment jobs status
deployment_jobs = {}

class DeploymentJob:
    def __init__(self, job_id, repo_url, app_id, location_id):
        self.job_id = job_id
        self.repo_url = repo_url
        self.app_id = app_id
        self.location_id = location_id
        self.status = "pending"
        self.start_time = datetime.now()
        self.end_time = None
        self.output = []
        self.error = None

def run_deployment_script(job):
    """Run the deployment script in a separate thread"""
    try:
        job.status = "running"
        logger.info(f"Starting deployment job {job.job_id}")
        
        # Path to the shell script
        script_path = os.path.join(os.path.dirname(__file__), "ai_agents_deployment.sh")
        
        if not os.path.exists(script_path):
            raise FileNotFoundError(f"Deployment script not found at {script_path}")
        
        # Prepare the command
        cmd = ["bash", script_path, job.repo_url, job.app_id, job.location_id]
        
        # Execute the script
        process = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            universal_newlines=True
        )
        
        # Capture output in real-time
        for line in process.stdout:
            line_stripped = line.strip()
            job.output.append(line_stripped)
            logger.info(f"Job {job.job_id}: {line_stripped}")
            
            # Check for specific error patterns
            if "YAML syntax validation failed" in line_stripped:
                logger.warning(f"Job {job.job_id}: YAML syntax validation issue detected")
            elif "STOPPING:" in line_stripped:
                logger.error(f"Job {job.job_id}: Critical error detected: {line_stripped}")
        
        process.wait()
        
        if process.returncode == 0:
            job.status = "completed"
            logger.info(f"Deployment job {job.job_id} completed successfully")
        else:
            job.status = "failed"
            job.error = f"Script exited with code {process.returncode}"
            logger.error(f"Deployment job {job.job_id} failed: {job.error}")
            
    except Exception as e:
        job.status = "failed"
        job.error = str(e)
        logger.error(f"Deployment job {job.job_id} failed with exception: {e}")
    
    finally:
        job.end_time = datetime.now()

@app.route('/', methods=['GET'])
def health_check():
    """Health check endpoint"""
    return jsonify({
        "service": "AI Agents Deployment Service",
        "status": "healthy",
        "timestamp": datetime.now().isoformat(),
        "version": "1.2.0",
        "endpoints": [
            "GET /",
            "GET /health",
            "GET /health/detailed",
            "POST /deploy",
            "POST /deploy/quick", 
            "GET /deploy/<job_id>/status",
            "GET /deploy/<job_id>/logs",
            "GET /deploy/jobs",
            "POST /debug/test-script",
            "POST /debug/validate-workflow"
        ]
    })

@app.route('/health', methods=['GET'])
def simple_health():
    """Simple health check for Docker healthcheck"""
    return jsonify({"status": "healthy"})

@app.route('/health/detailed', methods=['GET'])
def detailed_health():
    """Detailed health check with system information"""
    script_path = os.path.join(os.path.dirname(__file__), "ai_agents_deployment.sh")
    script_exists = os.path.exists(script_path)
    
    # Check active jobs
    active_jobs = len([job for job in deployment_jobs.values() if job.status == "running"])
    completed_jobs = len([job for job in deployment_jobs.values() if job.status == "completed"])
    failed_jobs = len([job for job in deployment_jobs.values() if job.status == "failed"])
    
    health_status = {
        "service": "AI Agents Deployment Service",
        "status": "healthy" if script_exists else "degraded",
        "timestamp": datetime.now().isoformat(),
        "version": "1.2.0",
        "system": {
            "deployment_script_available": script_exists,
            "script_path": script_path,
            "total_jobs": len(deployment_jobs),
            "active_jobs": active_jobs,
            "completed_jobs": completed_jobs,
            "failed_jobs": failed_jobs
        },
        "configuration": {
            "default_repo": "devops-automation-rnd-01",
            "default_app_id": "tax-risk-detection", 
            "default_location_id": "484c05f1-a0aa-4795-82ba-1cf856770bee"
        }
    }
    
    return jsonify(health_status)

@app.route('/deploy', methods=['POST'])
def deploy_agent():
    """Deploy an AI agent"""
    try:
        data = request.get_json()
        
        # Validate required parameters
        required_fields = ['repo_url', 'app_id', 'location_id']
        missing_fields = [field for field in required_fields if not data.get(field)]
        
        if missing_fields:
            return jsonify({
                "error": "Missing required fields",
                "missing_fields": missing_fields
            }), 400
        
        # Create deployment job
        job_id = str(uuid.uuid4())
        job = DeploymentJob(
            job_id=job_id,
            repo_url=data['repo_url'],
            app_id=data['app_id'],
            location_id=data['location_id']
        )
        
        deployment_jobs[job_id] = job
        
        # Start deployment in background thread
        thread = threading.Thread(target=run_deployment_script, args=(job,))
        thread.start()
        
        logger.info(f"Created deployment job {job_id} for repo: {data['repo_url']}")
        
        return jsonify({
            "message": "Deployment started",
            "job_id": job_id,
            "repo_url": data['repo_url'],
            "app_id": data['app_id'],
            "location_id": data['location_id']
        }), 202
        
    except Exception as e:
        logger.error(f"Error creating deployment job: {e}")
        return jsonify({"error": str(e)}), 500

@app.route('/deploy/<job_id>/status', methods=['GET'])
def get_deployment_status(job_id):
    """Get the status of a deployment job"""
    job = deployment_jobs.get(job_id)
    
    if not job:
        return jsonify({"error": "Job not found"}), 404
    
    response = {
        "job_id": job.job_id,
        "status": job.status,
        "repo_url": job.repo_url,
        "app_id": job.app_id,
        "location_id": job.location_id,
        "start_time": job.start_time.isoformat(),
        "end_time": job.end_time.isoformat() if job.end_time else None
    }
    
    if job.error:
        response["error"] = job.error
    
    return jsonify(response)

@app.route('/deploy/<job_id>/logs', methods=['GET'])
def get_deployment_logs(job_id):
    """Get the logs of a deployment job"""
    job = deployment_jobs.get(job_id)
    
    if not job:
        return jsonify({"error": "Job not found"}), 404
    
    return jsonify({
        "job_id": job.job_id,
        "status": job.status,
        "logs": job.output,
        "error": job.error
    })

@app.route('/deploy/jobs', methods=['GET'])
def list_deployment_jobs():
    """List all deployment jobs"""
    jobs = []
    for job in deployment_jobs.values():
        jobs.append({
            "job_id": job.job_id,
            "status": job.status,
            "repo_url": job.repo_url,
            "app_id": job.app_id,
            "location_id": job.location_id,
            "start_time": job.start_time.isoformat(),
            "end_time": job.end_time.isoformat() if job.end_time else None
        })
    
    return jsonify({"jobs": jobs})

@app.route('/deploy/quick', methods=['POST'])
def deploy_agent_quick():
    """Quick deploy endpoint with predefined parameters"""
    try:
        # Predefined parameters based on your requirements
        default_params = {
            'repo_url': 'devops-automation-rnd-01',
            'app_id': 'tax-risk-detection',
            'location_id': '484c05f1-a0aa-4795-82ba-1cf856770bee'
        }
        
        # Allow override of parameters if provided in request
        data = request.get_json() if request.is_json else {}
        
        # Use provided parameters or defaults
        repo_url = data.get('repo_url', default_params['repo_url'])
        app_id = data.get('app_id', default_params['app_id'])
        location_id = data.get('location_id', default_params['location_id'])
        
        # Create deployment job
        job_id = str(uuid.uuid4())
        job = DeploymentJob(
            job_id=job_id,
            repo_url=repo_url,
            app_id=app_id,
            location_id=location_id
        )
        
        deployment_jobs[job_id] = job
        
        # Start deployment in background thread
        thread = threading.Thread(target=run_deployment_script, args=(job,))
        thread.start()
        
        logger.info(f"Created quick deployment job {job_id} for repo: {repo_url}")
        
        return jsonify({
            "message": "Quick deployment started",
            "job_id": job_id,
            "repo_url": repo_url,
            "app_id": app_id,
            "location_id": location_id,
            "script_command": f"./ai_agents_deployment.sh {repo_url} {app_id} {location_id}"
        }), 202
        
    except Exception as e:
        logger.error(f"Error creating quick deployment job: {e}")
        return jsonify({"error": str(e)}), 500

@app.route('/debug/test-script', methods=['POST'])
def test_deployment_script():
    """Test deployment script without full execution"""
    try:
        data = request.get_json() if request.is_json else {}
        
        # Test parameters
        repo_url = data.get('repo_url', 'devops-automation-rnd-01')
        app_id = data.get('app_id', 'tax-risk-detection')
        location_id = data.get('location_id', '484c05f1-a0aa-4795-82ba-1cf856770bee')
        
        # Path to the shell script
        script_path = os.path.join(os.path.dirname(__file__), "ai_agents_deployment.sh")
        
        if not os.path.exists(script_path):
            return jsonify({
                "error": "Deployment script not found",
                "script_path": script_path,
                "script_exists": False
            }), 404
        
        # Test script with help or version flag
        try:
            test_result = subprocess.run(
                ["bash", script_path, "--help"],
                capture_output=True,
                text=True,
                timeout=10
            )
            
            return jsonify({
                "message": "Script test completed",
                "script_path": script_path,
                "script_exists": True,
                "test_command": f"bash {script_path} --help",
                "test_output": test_result.stdout,
                "test_errors": test_result.stderr,
                "test_return_code": test_result.returncode,
                "proposed_command": f"bash {script_path} {repo_url} {app_id} {location_id}"
            })
            
        except subprocess.TimeoutExpired:
            return jsonify({
                "message": "Script test timed out",
                "script_path": script_path,
                "script_exists": True,
                "note": "Script may be working but takes longer than expected"
            })
            
    except Exception as e:
        logger.error(f"Error testing deployment script: {e}")
        return jsonify({"error": str(e)}), 500

@app.route('/debug/validate-workflow', methods=['POST'])
def validate_workflow_file():
    """Validate a workflow file for YAML syntax"""
    try:
        data = request.get_json()
        
        if not data or 'workflow_content' not in data:
            return jsonify({"error": "Missing workflow_content in request body"}), 400
        
        workflow_content = data['workflow_content']
        
        # Save to temporary file for validation
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.yml', delete=False) as temp_file:
            temp_file.write(workflow_content)
            temp_file_path = temp_file.name
        
        try:
            # Validate using the same script method
            script_path = os.path.join(os.path.dirname(__file__), "ai_agents_deployment.sh")
            
            if os.path.exists(script_path):
                # Use the script's test function
                test_result = subprocess.run(
                    ["bash", script_path, "test", temp_file_path],
                    capture_output=True,
                    text=True,
                    timeout=30
                )
                
                return jsonify({
                    "validation_result": "completed",
                    "is_valid": test_result.returncode == 0,
                    "output": test_result.stdout,
                    "errors": test_result.stderr,
                    "return_code": test_result.returncode
                })
            else:
                return jsonify({
                    "error": "Deployment script not found for validation",
                    "script_path": script_path
                }), 404
                
        finally:
            # Clean up temporary file
            try:
                os.unlink(temp_file_path)
            except:
                pass
                
    except Exception as e:
        logger.error(f"Error validating workflow: {e}")
        return jsonify({"error": str(e)}), 500

@app.errorhandler(404)
def not_found(error):
    return jsonify({"error": "Endpoint not found"}), 404

@app.errorhandler(500)
def internal_error(error):
    logger.error(f"Internal server error: {error}")
    return jsonify({"error": "Internal server error"}), 500

if __name__ == '__main__':
    # Ensure the script exists
    script_path = os.path.join(os.path.dirname(__file__), "ai_agents_deployment.sh")
    if not os.path.exists(script_path):
        logger.warning(f"Deployment script not found at {script_path}")
        logger.warning("Please ensure ai_agents_deployment.sh is in the same directory as this script")
    
    # Run the Flask app
    port = int(os.environ.get('PORT', 5000))
    debug = os.environ.get('DEBUG', 'False').lower() == 'true'
    
    logger.info(f"Starting AI Agents Deployment Service on port {port}")
    app.run(host='0.0.0.0', port=port, debug=debug)
