# ER / EER diagrams — `ecommerce_adbms`

| Diagram | File | Meaning |
|---|---|---|
| Block 1 baseline ER | `er_block1.png` / `.svg` / `.dot` | schema exactly as created by `sql/01_schema_and_seed.sql` |
| Block 3 refined EER | `eer_block3.png` / `.svg` / `.dot` | schema after `sql/06_normalization.sql` (BCNF) plus the Block 2 audit table |

Legend: **PK** primary key, **FK** foreign key, **UK** unique key, crow's foot = "many" side of a 1:N relationship, dashed arrow = trigger-written log (no FK).

![Block 1 ER](er_block1.png)

![Block 3 EER](eer_block3.png)

## EER notes (Week 6 — enhanced ER)

* **Specialisation / generalisation:** `users` is a generalisation of *customer*, *seller* and *admin*. The sub-types have no attributes of their own yet, so the single-table mapping with the discriminator column `role` is used (no NULL-heavy columns, no extra joins). If sellers later need their own attributes (tax id, payout account) split them into a `sellers` table with a 1:1 FK to `users`.
* **Recursive relationship:** `categories.parent_category_id` (adjacency list, 1:N to itself).
* **Weak-entity-like tables:** `order_items` depends on `orders` (ON DELETE CASCADE).
* **Associative entity:** `order_items` resolves M:N `orders` ↔ `products` and carries `quantity` and the `unit_price` snapshot; `inventory` resolves M:N `products` ↔ `warehouses` and carries the stock quantities.
* **Derived attribute:** `orders.total_amount` (kept on purpose, maintained by triggers).

## Mermaid version (renders on GitHub)

```mermaid
erDiagram
    users ||--o{ addresses : has
    users ||--o{ orders : places
    addresses ||--o{ orders : "ships to"
    countries ||--o{ cities : contains
    cities ||--o{ addresses : located_in
    cities ||--o{ warehouses : located_in
    warehouses ||--o{ inventory : stores
    categories ||--o{ categories : parent_of
    categories ||--o{ products : classifies
    products ||--o{ inventory : stocked_as
    products ||--o{ order_items : ordered_as
    orders ||--o{ order_items : contains
    orders ||--o{ payments : paid_by
    users { bigint user_id PK
            varchar email UK
            enum role }
    orders { bigint order_id PK
             bigint user_id FK
             bigint shipping_address_id FK
             enum order_status
             decimal total_amount "derived" }
    order_items { bigint order_item_id PK
                  bigint order_id FK
                  bigint product_id FK
                  int quantity
                  decimal unit_price "snapshot" }
```
