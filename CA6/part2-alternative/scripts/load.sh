#!/usr/bin/env bash
# CA6 Part 2 - traffic generator for the Bookstore, run on the proxy VM (goes through Nginx):
#   vagrant ssh proxy -c "bash /vagrant/scripts/load.sh 900"
# Reads books and orders and creates an order every 5 iterations (feeds the business metrics).
# Prints a line (with the time) whenever the HTTP status of GET /books changes: timeline evidence.
DURATION=${1:-600}
END=$((SECONDS + DURATION))
n=0
last=""
echo "$(date +%T) load.sh: ${DURATION}s de trafego para http://localhost (Ctrl+C para parar)"
while [ "$SECONDS" -lt "$END" ]; do
  code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' http://localhost/books)
  curl -s -o /dev/null -m 10 http://localhost/orders
  if [ $((n % 5)) -eq 0 ]; then
    curl -s -o /dev/null -m 10 -X POST -H 'Content-Type: application/json' -d '{}' http://localhost/orders
  fi
  if [ "$code" != "$last" ]; then
    echo "$(date +%T) GET /books -> HTTP $code"
    last=$code
  fi
  n=$((n + 1))
  sleep 0.2
done
echo "$(date +%T) load.sh: fim ($n iteracoes)"