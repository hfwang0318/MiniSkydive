import os

# Starlette's TestClient sends "Host: testserver". The local API guard (skydive_agent.api.security)
# only accepts localhost / IP literals by default, so allow that test-only name here.
os.environ.setdefault("SKYDIVE_ALLOWED_HOSTS", "testserver")
