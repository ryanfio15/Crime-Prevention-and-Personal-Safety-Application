"""Saturation and runaway queries answer 503 with Retry-After (F7).

TestClient(app) without `with`: the lifespan would open a real pool."""

from __future__ import annotations

from fastapi.testclient import TestClient
from psycopg.conninfo import conninfo_to_dict
from psycopg.errors import QueryCanceled
from psycopg_pool import PoolTimeout

from safety.api import main


def _no_pool():
    raise PoolTimeout("couldn't get a connection after 10.00 sec")
    yield  # pragma: no cover - makes this a generator dependency like get_conn


def _dummy_conn():
    yield object()


def test_pool_timeout_is_503_with_retry_after():
    main.app.dependency_overrides[main.get_conn] = _no_pool
    r = TestClient(main.app).get("/api/v1/cities")
    assert r.status_code == 503
    assert r.headers["retry-after"] == "5"
    assert r.json() == {"detail": "The service is busy; retry shortly."}


def test_statement_timeout_is_503(monkeypatch):
    def cancelled(conn):
        raise QueryCanceled("canceling statement due to statement timeout")

    main.app.dependency_overrides[main.get_conn] = _dummy_conn
    monkeypatch.setattr(main.repo, "list_cities", cancelled)
    r = TestClient(main.app).get("/api/v1/cities")
    assert r.status_code == 503
    assert r.headers["retry-after"] == "5"


def test_statement_timeout_is_only_on_the_api_pool():
    from safety.config import settings

    assert settings.api_statement_timeout_ms == 15000
    assert settings.api_pool_timeout_seconds == 10.0


def test_lifespan_builds_the_pool_with_both_timeouts(monkeypatch):
    # P4: the settings above are only worth something if the pool is built with
    # them. A fake pool records the ConnectionPool(...) call the lifespan makes.
    from safety.config import settings

    captured = {}

    class FakePool:
        check_connection = staticmethod(lambda conn: None)

        def __init__(self, conninfo, **kw):
            captured.update(kw, conninfo=conninfo)

        def wait(self, timeout=None):
            pass

        def close(self):
            pass

    monkeypatch.setattr(settings, "postgres_password", "x")  # F20: dsn refuses an empty one
    monkeypatch.setattr(main, "ConnectionPool", FakePool)
    with TestClient(main.app):
        pass
    assert captured["kwargs"]["options"] == f"-c statement_timeout={settings.api_statement_timeout_ms}"
    assert captured["timeout"] == settings.api_pool_timeout_seconds


def test_dsn_requires_a_password(monkeypatch):
    # F20: no default password; the dsn refuses to build without one.
    import pytest

    from safety.config import Settings

    monkeypatch.delenv("POSTGRES_PASSWORD", raising=False)
    with pytest.raises(RuntimeError, match="POSTGRES_PASSWORD"):
        Settings(_env_file=None, postgres_password="").dsn
    assert conninfo_to_dict(Settings(_env_file=None, postgres_password="x").dsn)["password"] == "x"


def test_dsn_survives_url_hostile_password_characters():
    """A password is a value, not part of the DSN's grammar.

    `openssl rand -base64 36` (DEPLOY.md) emits "/" and "+" routinely. Built as
    a postgresql:// URL, an unescaped "/" ended the authority: libpq took the
    username as the host and half the password as the port, failing with
    "failed to resolve host" / "Servname not supported for ai_socktype" and
    then a PoolTimeout, with nothing naming the password as the cause.
    """
    from safety.config import Settings

    password = "9hr/Ld+YSO=jqJ 8Zb'URn@rD:bj9c\\RVRxSM"
    parsed = conninfo_to_dict(
        Settings(
            _env_file=None,
            postgres_password=password,
            postgres_user="safety",
            postgres_db="safety",
            postgres_host="db",
            postgres_port=5432,
        ).dsn
    )
    assert parsed["password"] == password
    assert parsed["host"] == "db"
    assert parsed["port"] == "5432"
    assert parsed["user"] == "safety"
    assert parsed["dbname"] == "safety"
