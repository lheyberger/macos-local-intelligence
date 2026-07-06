BIN   = fm-shim
SRC   = fm-shim.swift
PLIST = fm-shim.plist
USER  = $(shell whoami)

TARGET_BIN   = $(HOME)/.fm-shim/$(BIN)
TARGET_PLIST = $(HOME)/Library/LaunchAgents/com.$(USER).$(PLIST)


##
## BUILD
##
$(BIN): $(SRC)
	swiftc -O $(SRC) -o $(BIN)

build: $(BIN)

.PHONY: build

##
## INSTALL
##
install-bin: build
	mkdir -p $(dir $(TARGET_BIN))
	cp $(BIN) $(TARGET_BIN)

install-plist:
	mkdir -p $(dir $(TARGET_PLIST))
	sed "s|USER|$(USER)|g" $(PLIST) > $(TARGET_PLIST)

install-service:
	launchctl bootstrap gui/$(shell id -u) $(TARGET_PLIST)

install: install-bin install-plist install-service

.PHONY: install-bin install-plist install-service install

##
## UNINSTALL & CLEAN
##
uninstall-bin:
	rm -f $(TARGET_BIN)
	rmdir $(dir $(TARGET_BIN)) || echo "skipping non-empty $(dir $(TARGET_BIN))"

uninstall-plist:
	rm -f $(TARGET_PLIST)

uninstall-service:
	launchctl bootout gui/$(shell id -u)/com.$(USER).$(BIN) || true

uninstall: uninstall-service uninstall-plist uninstall-bin

clean:
	rm -f $(BIN)

.PHONY: uninstall-bin uninstall-plist uninstall-service uninstall clean
