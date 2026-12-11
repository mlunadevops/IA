apt install python3.14-venv
python3 -m venv venv
source venv/bin/activate
pip install fastapi uvicorn requests
pip freeze > requirements.txt
