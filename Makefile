.PHONY: build universal install test test-native
build:
	./scripts/build-app.sh
universal:
	./scripts/build-app.sh universal
install:
	./scripts/build-app.sh native "$$HOME/Applications/Fauteuil.app"
test:
	PYTHONPATH=app PYTHONDONTWRITEBYTECODE=1 python3 -W ignore::ResourceWarning -m unittest discover -s tests/python -p 'test_*.py'
	bash -n ytmp4.sh scripts/build-app.sh
test-native:
	bash tests/macos/run.sh
