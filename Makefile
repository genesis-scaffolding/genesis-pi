.PHONY: help build-context build smoke check-guest run clean version

# The image's source. Not a pin: it names where the image comes from.
IMAGE_SOURCE ?= https://github.com/genesis-scaffolding/genesis-pi

# -----------------------------------------------------------------------------
# Meta
# -----------------------------------------------------------------------------

help:
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		sed 's/##/  /' | \
		while read -r cmd desc; do \
			printf "%-15s %s\n" "$$cmd" "$$desc"; \
		done

version:  ## Print the image's version and its pins
	@set -a; . ./versions.env; set +a; \
	printf 'genesis-pi %s (toolchain %s, pi %s, pi-web %s)\n' \
		"$$IMAGE_VERSION" "$$GENESIS_AGENT_TOOLS_REF" "$$PI_VERSION" "$$PI_WEB_VERSION"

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
		--build-arg GENESIS_AGENT_TOOLS_REF="$$GENESIS_AGENT_TOOLS_REF" \
		--build-arg IMAGE_VERSION="$$IMAGE_VERSION" \
		--build-arg IMAGE_REVISION="$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)" \
		--build-arg IMAGE_SOURCE="$(IMAGE_SOURCE)" \
		--build-arg FRONTDOOR_PORT="$$FRONTDOOR_PORT" \
		--build-arg INSTALL_CHROMIUM="$(if $(INSTALL_CHROMIUM),$(INSTALL_CHROMIUM),0)" \
		-t genesis-pi:local \
		-f .build-context/Dockerfile \
		.build-context

smoke:  ## Run the local QA gates against genesis-pi:local
	bash scripts/smoke.sh genesis-pi:local

check-guest:  ## Check the brig guest requirements against genesis-pi:local
	bash scripts/check-guest-image.sh genesis-pi:local

run:  ## Run the image locally (the front door on the pinned port)
	@set -a; . ./versions.env; set +a; \
	docker run --rm -p "$$FRONTDOOR_PORT:$$FRONTDOOR_PORT" genesis-pi:local

# -----------------------------------------------------------------------------
# Utility
# -----------------------------------------------------------------------------

clean:  ## Remove the build context
	rm -rf .build-context
