#!/bin/sh
# Startskript: containern kör bara det här. Koden i /app kommer från ConfigMap.
echo "Startar todo-app ($(python --version))"
exec python -u /app/app.py
