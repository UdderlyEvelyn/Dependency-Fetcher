# Dependency-Fetcher -- pinned, verified dependency installs.

.PHONY: test check

test:
	./tests/test-dependency-fetcher.sh

check:
	@for f in lib/dependency-fetcher.sh tools/fetch-dep.sh consumer/fetch-dependency.sh tests/test-dependency-fetcher.sh; do bash -n "$$f" || exit 1; done
	./tests/test-dependency-fetcher.sh
