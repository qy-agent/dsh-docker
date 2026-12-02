CONTAINER_ENGINE ?= $(shell command -v docker >/dev/null 2>&1 && echo docker || echo podman)
IMAGE ?= dsh-docker:local
UPGRADE_FROM ?=
CONTAINER_NETWORK ?=
IMAGE_FORMAT_OPTION = $(if $(filter podman,$(notdir $(CONTAINER_ENGINE))),--format docker,)

.PHONY: build test smoke upgrade-test lock

build:
	$(CONTAINER_ENGINE) build $(IMAGE_FORMAT_OPTION) $(if $(CONTAINER_NETWORK),--network $(CONTAINER_NETWORK),) -t $(IMAGE) .

test:
	@for script in scripts/*.sh tests/smoke.sh; do bash -n "$$script" || exit 1; done
	node --test tests/*.test.mjs
	python3 -m unittest discover -s tests -p 'test_*.py' -v

smoke:
	CONTAINER_ENGINE=$(CONTAINER_ENGINE) DSH_TEST_IMAGE=$(IMAGE) bash tests/smoke.sh

upgrade-test:
	@test -n "$(UPGRADE_FROM)" || { printf 'Set UPGRADE_FROM to the previous image.\n' >&2; exit 1; }
	CONTAINER_ENGINE=$(CONTAINER_ENGINE) DSH_TEST_IMAGE=$(IMAGE) DSH_TEST_UPGRADE_FROM=$(UPGRADE_FROM) bash tests/smoke.sh

lock:
	CONTAINER_ENGINE=$(CONTAINER_ENGINE) CONTAINER_NETWORK=$(CONTAINER_NETWORK) bash scripts/update-lockfiles.sh
