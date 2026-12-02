# Shortcuts for day-to-day operation. Run on the server, in the repo folder.
.PHONY: up down ps logs certs backup deploy test

up:        ## start or update the whole stack
	docker compose up -d --remove-orphans

down:      ## stop and remove containers (volumes are kept)
	docker compose down

ps:        ## container status and health
	docker compose ps

logs:      ## follow logs of every service (or: make logs s=nginx)
	docker compose logs -f --tail=100 $(s)

certs:     ## first-time Let's Encrypt certificate
	./scripts/init-letsencrypt.sh

backup:    ## back up Grafana data, certificates and .env
	./scripts/backup.sh

deploy:    ## deploy an app image tag with rollback (make deploy tag=abc123)
	./scripts/deploy.sh $(tag)

test:      ## run the app tests locally
	cd app && python -m pytest -q
