sudo apt install python3-pip
# 1. Install pipx 
sudo apt install pipx
# 2. Install llm with pipx
pipx install llm
# 3. Ensure ~/.local/bin is in PATH
pipx ensurepath
# 4. Install llm with pipx
pipx install llm
# 5. Make the PATH take effect
source ~/.bashrc
# 6. Verify that llm is available
llm --version
# 7. Then install the Ollama plugin
llm install llm-ollama
# 8. Instalar la librería oficial de Tavily en el entorno de llm
pipx inject llm tavily-python


sudo apt install python3-pip
sudo apt install pipx
pipx install llm
pipx ensurepath
source ~/.bashrc
llm --version
