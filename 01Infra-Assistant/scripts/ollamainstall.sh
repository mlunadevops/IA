#Downloading Ollama
curl -fsSL https://ollama.com/install.sh | sh
#Verifing the correct install
ollama --version
curl http://127.0.0.1:11434/api/version
#Initializing the ollama service
sudo systemctl start ollama
