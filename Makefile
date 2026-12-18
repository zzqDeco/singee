.PHONY: gen check-gen check-arch check-ops check xcodeproj

gen:
	bash ops/codegen.sh

check-gen:
	bash ops/codegen.sh --check

check-arch:
	bash ops/check-architecture.sh

check-ops:
	python3 -m unittest discover -s ops -p 'test_*.py' -v

check: check-arch check-ops

xcodeproj:
	xcodegen generate --spec apps/Singee/project.yml
