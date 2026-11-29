import json

record_text = '{"id":42,"name":"Ada\\nLovelace","is_active":true,"email":null,"tags":["compiler","runtime"],"counts":{"views":7,"likes":3},"profile":{"city":"Porto","score":1.5}}'
text = "[" + ",".join([record_text] * 256) + "]"

total = 0
for _ in range(1000):
    records = json.loads(text)
    for record in records:
        total += record["id"] + len(record["name"]) + len(record["tags"]) + record["counts"].get("likes", 0)
    encoded = json.dumps(records, separators=(",", ":"))
    total += len(encoded)
print(total)
