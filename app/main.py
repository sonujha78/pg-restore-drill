import os
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, Field

DSN = (
    f"host={os.getenv('DB_HOST', 'localhost')} "
    f"port={os.getenv('DB_PORT', '5432')} "
    f"dbname={os.getenv('DB_NAME', 'app')} "
    f"user={os.getenv('DB_USER', 'app')} "
    f"password={os.getenv('DB_PASSWORD', 'app')} "
    "connect_timeout=3"
)

pool = ConnectionPool(DSN, min_size=1, max_size=10, open=False)

SCHEMA = """
CREATE TABLE IF NOT EXISTS orders (
    id         BIGSERIAL PRIMARY KEY,
    item       TEXT        NOT NULL,
    quantity   INTEGER     NOT NULL CHECK (quantity > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
"""


@asynccontextmanager
async def lifespan(app: FastAPI):
    pool.open(wait=False)
    try:
        with pool.connection(timeout=5) as conn:
            conn.execute(SCHEMA)
    except Exception as exc:
        print(f"startup: schema init skipped, db not ready: {exc}")
    yield
    pool.close()


app = FastAPI(title="orders-api", lifespan=lifespan)


class OrderIn(BaseModel):
    item: str = Field(min_length=1, max_length=100)
    quantity: int = Field(gt=0, le=1000)


@app.get("/livez")
def livez():
    return {"status": "alive"}


@app.get("/readyz")
def readyz():
    try:
        with pool.connection(timeout=2) as conn:
            conn.execute("SELECT 1")
    except Exception:
        raise HTTPException(status_code=503, detail="database unavailable")
    return {"status": "ready"}


@app.post("/orders", status_code=201)
def create_order(order: OrderIn):
    try:
        with pool.connection(timeout=3) as conn:
            conn.execute(SCHEMA)
            row = conn.execute(
                "INSERT INTO orders (item, quantity) VALUES (%s, %s) "
                "RETURNING id, created_at",
                (order.item, order.quantity),
            ).fetchone()
    except Exception:
        raise HTTPException(status_code=503, detail="database unavailable")
    return {"id": row[0], "created_at": row[1].isoformat()}


@app.get("/orders/count")
def count_orders():
    try:
        with pool.connection(timeout=3) as conn:
            row = conn.execute(
                "SELECT count(*), max(created_at) FROM orders"
            ).fetchone()
    except Exception:
        raise HTTPException(status_code=503, detail="database unavailable")
    return {"count": row[0], "latest": row[1].isoformat() if row[1] else None}
