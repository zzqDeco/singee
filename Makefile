.PHONY: gen check-gen check-arch check-ops check-design check-design-strict check xcodeproj

gen:
	bash ops/codegen.sh

check-gen:
	bash ops/codegen.sh --check

check-arch:
	bash ops/check-architecture.sh

check-ops:
	python3 -m unittest discover -s ops -p 'test_*.py' -v

check-design:
	bash ops/check-design-system.sh --report

check-design-strict:
	bash ops/check-design-system.sh --strict

check: check-arch check-ops check-design-strict

xcodeproj:
	xcodegen generate --spec apps/Singee/project.yml
