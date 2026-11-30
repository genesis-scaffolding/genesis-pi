.PHONY: help install install-dev lint format typecheck test build-context build smoke run clean

# -----------------------------------------------------------------------------
# Meta
# -----------------------------------------------------------------------------

help:
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		sed 's/##/  /' | \
		while read -r cmd desc; do \
			printf "%-15s %s\n" "$$cmd" "$$desc"; \
		done

# -----------------------------------------------------------------------------
# Install
# -----------------------------------------------------------------------------

install:  ## Install dependencies
	uv sync --group dev

install-dev:  ## Install dependencies including dev tools
	uv sync --group dev

# -----------------------------------------------------------------------------
# Code quality
# -----------------------------------------------------------------------------

lint:  ## Auto-fix and check lint issues
	uv run ruff check src/ tests/ --fix

format:  ## Format code with ruff
	uv run ruff format src/ tests/

typecheck:  ## Run pyright type checker
	uv run pyright src/ tests/

# -----------------------------------------------------------------------------
# Test
# -----------------------------------------------------------------------------

test:  ## Run the unit tests
	uv run pytest -v

# -----------------------------------------------------------------------------
# Image
# -----------------------------------------------------------------------------

build-context:  ## Assemble the docker build context in .build-context
	bash scripts/assemble-context.sh

build: build-context  ## Build the image locally (reads versions.env for the pins)
	@set -a; . ./versions.env; set +a; \
	docker build \
		--build-arg NODE_IMAGE="$$NODE_IMAGE" \
		--build-arg PI_VERSION="$$PI_VERSION" \
		--build-arg PI_WEB_VERSION="$$PI_WEB_VERSION" \
		--build-arg UV_VERSION="$$UV_VERSION" \
		--build-arg PYTHON_VERSION="$$PYTHON_VERSION" \
		--build-arg PLAYWRIGHT_VERSION="$$PLAYWRIGHT_VERSION" \
		--build-arg MY_AGENT_SKILLS_REF="$$MY_AGENT_SKILLS_REF" \
		$(if $(filter 0,$(INSTALL_CHROMIUM)),--build-arg INSTALL_CHROMIUM=0,) \
		-t genesis-pi:local \
		-f .build-context/Dockerfile \
		.build-context

smoke:  ## Run the local QA gates against genesis-pi:local
	bash scripts/smoke.sh genesis-pi:local

run:  ## Run the image locally (the front door on :30141)
	docker run --rm -p 30141:30141 genesis-pi:local

# -----------------------------------------------------------------------------
# Utility
# -----------------------------------------------------------------------------

clean:  ## Remove caches and the build context
	uv clean
	rm -rf .build-context
	find . -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null || true
	find . -type f -name "*.pyc" -delete
