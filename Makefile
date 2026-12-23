.PHONY: all build test install package bench idle lab peers verify
all: build
build:
	bash tools/build.sh
test:
	bash tools/check.sh
install: build test
	bash tools/install.sh
package: build test lab
	bash tools/package.sh
bench:
	bash tools/check.sh bench stress mixed
idle: build
	python3 tools/idle.py
lab: build
	bash tools/lab.sh
peers:
	python3 tools/peercheck.py local 127.0.0.1
verify: test lab peers
.PHONY: timing clean-check
timing: build
	python3 tools/timing.py
clean-check:
	bash tools/clean-check.sh
