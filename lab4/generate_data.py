import math
import random
from datetime import date, datetime, time, timedelta

import psycopg
from faker import Faker

# андроиды 19 и 20 новые
ANDROID_IDS = list(range(1, 19))

# параметры генерации
DSN = "dbname=alcotronic host=localhost"
CLIENTS = 300
ORDERS = 5000
MONTHS = 12
SEED = 42


class AndroidSchedule:
    """Занятость андроидов."""

    def __init__(self):
        self.busy = {a: [] for a in ANDROID_IDS}

    def is_free(self, android_id, start, end):
        return all(end <= s or start >= e for s, e in self.busy[android_id])

    def free_androids(self, start, end):
        return [a for a in ANDROID_IDS if self.is_free(a, start, end)]

    def book(self, android_ids, start, end):
        for a in android_ids:
            self.busy[a].append((start, end))


def load_reference_data(cur):
    cur.execute("SELECT count(*) FROM android") #чтение бд
    if cur.fetchone()[0] == 0:
        raise SystemExit("Справочники пусты: сначала выполните seed.sql")

    cur.execute("SELECT id FROM technician")
    technicians = [r[0] for r in cur.fetchall()]

    cur.execute("SELECT id FROM topic")
    topics = [r[0] for r in cur.fetchall()]

    cur.execute("SELECT shop_id, product_id FROM shop_product WHERE stock > 0")
    shop_products = {}
    for shop_id, product_id in cur.fetchall():
        shop_products.setdefault(shop_id, []).append(product_id)

    cur.execute("SELECT id, start_date, end_date FROM promotion WHERE price > 0")
    promotions = cur.fetchall()

    return technicians, topics, shop_products, promotions


def make_clients(fake, n):
    """Клиенты с уникальными ФИО."""
    clients, names = [], set()
    while len(clients) < n:
        if random.random() < 0.5:
            name = f"{fake.last_name_male()} {fake.first_name_male()} {fake.middle_name_male()}"
        else:
            name = f"{fake.last_name_female()} {fake.first_name_female()} {fake.middle_name_female()}"
        if name in names:
            continue
        names.add(name)
        birth = fake.date_of_birth(minimum_age=19, maximum_age=70)
        age = (date.today() - birth).days // 365
        experience = random.randint(0, min(age - 18, 35))
        address = f"Москва, {fake.street_address()}"
        clients.append((len(clients) + 1, name, birth, address, experience, "client"))
    return clients


def random_start(day_from, day_to):
    """Случайное время начала вызова; чаще всего вечером."""
    day = day_from + timedelta(days=random.randrange((day_to - day_from).days))
    hour = random.choices(
        [12, 14, 16, 18, 19, 20, 21, 22, 23, 0, 1],
        weights=[2, 3, 5, 9, 12, 14, 14, 12, 9, 5, 3],
    )[0]
    start = datetime.combine(day, time(hour, random.choice([0, 15, 30, 45])))
    if hour < 12:
        start += timedelta(days=1)
    return start


def main():
    random.seed(SEED)
    Faker.seed(SEED)
    fake = Faker("ru_RU")

    now = datetime.now().replace(second=0, microsecond=0)
    period_from = (date.today() - timedelta(days=30 * MONTHS)).replace(day=1)
    period_to = date.today() + timedelta(days=4)  # бронь

    with psycopg.connect(DSN) as conn, conn.cursor() as cur: #открываем базу
        technicians, topics, shop_products, promotions = load_reference_data(cur)

        cur.execute("TRUNCATE order_android, order_topic, order_product, orders, "
                    "call_book, client RESTART IDENTITY")

        # учетная книга
        book = (1, period_from, period_to + timedelta(days=1))

        clients = make_clients(fake, CLIENTS)
        active = [c[0] for c in clients[: int(len(clients) * 0.95)]]
        weights = [min(random.paretovariate(1.5), 10) for _ in active]

        # заказы
        schedule = AndroidSchedule()
        orders = []
        attempts = 0
        while len(orders) < ORDERS and attempts < ORDERS * 20:
            attempts += 1
            hours = random.choices([1, 2, 3, 4, 5, 6], weights=[35, 30, 18, 10, 5, 2])[0]
            start = random_start(period_from, period_to)
            end = start + timedelta(hours=hours)

            n_androids = random.choices([1, 2, 3], weights=[85, 12, 3])[0]
            free = schedule.free_androids(start, end)
            if len(free) < n_androids:
                continue  # все андроиды заняты — пробуем другое время
            androids = random.sample(free, n_androids)
            schedule.book(androids, start, end)

            #акции
            active_promos = [p_id for p_id, p_from, p_to in promotions
                             if p_from <= start.date() <= p_to]
            promotion_id = None
            if active_promos and random.random() < 0.15:
                promotion_id = random.choice(active_promos)

            # со своим можно
            extra = random.random() < 0.4
            shop_id, products = None, []
            if extra:
                shop_id = random.choice(list(shop_products))
                available = shop_products[shop_id]
                chosen = random.sample(available, random.randint(1, min(4, len(available))))
                products = [(p, random.randint(1, 3)) for p in chosen]

            completed = end <= now
            orders.append({
                "book_id": 1,
                "client_id": random.choices(active, weights=weights)[0],
                "shop_id": shop_id,
                "technician_id": random.choice(technicians),
                "promotion_id": promotion_id,
                "started_at": start,
                "hours": hours,
                "android_name": fake.first_name(),
                "extra_service": extra,
                "is_paid": completed or random.random() < 0.7,
                "is_completed": completed,
                "androids": androids,
                "topics": random.sample(topics, random.randint(1, 3)),
                "products": products,
            })

        # клиент месяца
        cur.execute("SELECT id FROM promotion WHERE price = 0")
        special_promo = cur.fetchone()[0]
        experience = {c[0]: c[4] for c in clients}
        month = period_from
        while True:
            next_month = (month.replace(day=28) + timedelta(days=4)).replace(day=1)
            event_start = datetime.combine(next_month, time(20, 0))
            if event_start + timedelta(hours=1) > now:
                break
            hours_by_client = {}
            for o in orders:
                if month <= o["started_at"].date() < next_month and o["promotion_id"] != special_promo:
                    hours_by_client[o["client_id"]] = hours_by_client.get(o["client_id"], 0) + o["hours"]
            if hours_by_client:
                best = max(hours_by_client, key=lambda c: experience[c] * hours_by_client[c])
                event_end = event_start + timedelta(hours=1)
                free = schedule.free_androids(event_start, event_end)
                androids = random.sample(free, math.floor(len(free) * 0.8))
                if androids:
                    schedule.book(androids, event_start, event_end)
                    orders.append({
                        "book_id": 1, "client_id": best, "shop_id": None,
                        "technician_id": random.choice(technicians),
                        "promotion_id": special_promo, "started_at": event_start,
                        "hours": 1, "android_name": fake.first_name(),
                        "extra_service": False, "is_paid": True, "is_completed": True,
                        "androids": androids, "topics": random.sample(topics, 2),
                        "products": [],
                    })
            month = next_month

        # id заказов
        orders.sort(key=lambda o: o["started_at"])
        order_androids, order_topics, order_products = [], [], []
        for order_id, o in enumerate(orders, start=1):
            o["id"] = order_id
            order_androids += [(order_id, a) for a in o["androids"]]
            order_topics += [(order_id, t) for t in o["topics"]]
            order_products += [(order_id, p, q) for p, q in o["products"]]

        #запись в бд
        def copy(table, columns, rows):
            with cur.copy(f"COPY {table} ({', '.join(columns)}) FROM STDIN") as cp:
                for row in rows:
                    cp.write_row(row)

        copy("call_book", ["id", "period_start", "period_end"], [book])
        copy("client", ["id", "full_name", "birth_date", "address",
                        "alco_experience", "access_rights"], clients)
        order_columns = ["id", "book_id", "client_id", "shop_id", "technician_id",
                         "promotion_id", "started_at", "hours", "android_name",
                         "extra_service", "is_paid", "is_completed"]
        copy("orders", order_columns, ([o[c] for c in order_columns] for o in orders))
        copy("order_android", ["order_id", "android_id"], order_androids)
        copy("order_topic", ["order_id", "topic_id"], order_topics)
        copy("order_product", ["order_id", "product_id", "quantity"], order_products)

        # сдвиг счётчиков identity
        for table in ("call_book", "client", "orders"):
            cur.execute(f"SELECT setval(pg_get_serial_sequence('{table}', 'id'), "
                        f"(SELECT MAX(id) FROM {table}))")

    print(f"Книг: 1, клиентов: {len(clients)}, заказов: {len(orders)}")
    print(f"Андроидов в заказах: {len(order_androids)}, тем: {len(order_topics)}, "
          f"покупок: {len(order_products)}")
    if len(orders) < ORDERS:
        print(f"Внимание: удалось разместить меньше заказов, чем запрошено ({ORDERS}): "
              f"андроидов не хватает. Увеличьте MONTHS.")


if __name__ == "__main__":
    main()
