terraform {
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }
  }
}

provider "docker" {}

# Coder built-ins
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}
data "coder_provisioner" "me" {}

variable "image" {
  description = "Base image for the dev container"
  type        = string
  default     = "ubuntu:24.04"
}

# Persistent home/work volume per workspace
resource "docker_volume" "work" {
  name = "coder-${data.coder_workspace_owner.me.id}-${data.coder_workspace.me.id}-work"
}

# Pull the base image
resource "docker_image" "ws" {
  name = var.image
}

# The Coder agent runs *inside* the container and executes startup_script.
resource "coder_agent" "main" {
  os   = "linux"
  arch = "amd64"

  # Everything your devs need is installed here on first boot.
  startup_script = <<'SCRIPT'
set -eux

# You start as root in ubuntu:24.04
export DEBIAN_FRONTEND=noninteractive

# Tools
apt-get update
apt-get install -y --no-install-recommends \
  build-essential gdb cmake ninja-build clangd git curl ca-certificates pkg-config

# Workspace path (persisted)
mkdir -p /work
chown -R root:root /work

# Seed a minimal C++ project if missing
if [ ! -e /work/CMakeLists.txt ]; then
  cat >/work/CMakeLists.txt <<'CMAKE'
cmake_minimum_required(VERSION 3.22)
project(hello LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
add_executable(hello hello.cpp)
CMAKE

  cat >/work/hello.cpp <<'CPP'
#include <iostream>
int main() {
  std::cout << "Hello from Coder C++ template!" << std::endl;
  return 0;
}
CPP
fi

# Install code-server (web VS Code)
if ! command -v code-server >/dev/null 2>&1; then
  curl -fsSL https://code-server.dev/install.sh | sh
fi

# Install useful extensions
code-server --install-extension ms-vscode.cpptools || true
code-server --install-extension ms-vscode.cmake-tools || true
code-server --install-extension llvm-vs-code-extensions.vscode-clangd || true

# Make a helper build dir
mkdir -p /work/build

# Done—agent keeps running; apps (below) will be launched by Coder
SCRIPT
}

# The dev container that hosts the agent
resource "docker_container" "dev" {
  image      = docker_image.ws.image_id
  name       = "coder-${data.coder_workspace.me.name}"
  tty        = true
  stdin_open = true

  # Persist user data
  mounts {
    target = "/work"
    type   = "volume"
    source = docker_volume.work.name
  }

  # Start the Coder agent
  command = ["sh", "-lc", coder_agent.main.init_script]

  # Helpful labels for admin visibility
  labels = {
    "coder.owner"     = data.coder_workspace_owner.me.email
    "coder.workspace" = data.coder_workspace.me.name
  }

  # Optional: give container more shared memory (useful for big builds)
  shm_size = 1 * 1024 * 1024 * 1024
}

# Expose a "VS Code" app (code-server) in the Coder UI
resource "coder_app" "code" {
  agent_id     = coder_agent.main.id
  display_name = "VS Code"
  slug         = "code"
  icon         = "vscode"
  url          = "http://localhost:13337/?folder=/work"
  command      = "code-server --bind-addr 0.0.0.0:13337 --auth none /work"
  healthcheck {
    url      = "http://localhost:13337/healthz"
    interval = 10
  }
}

# Optional: a terminal app that starts in /work
resource "coder_app" "terminal" {
  agent_id     = coder_agent.main.id
  display_name = "Terminal"
  slug         = "terminal"
  icon         = "terminal"
  command      = "bash -lc 'cd /work; exec bash'"
}
