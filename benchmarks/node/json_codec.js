const recordText = '{"id":42,"name":"Ada\\nLovelace","is_active":true,"email":null,"tags":["compiler","runtime"],"counts":{"views":7,"likes":3},"profile":{"city":"Porto","score":1.5}}';
const rows = [];
for (let i = 0; i < 256; i++) {
  rows.push(recordText);
}
const text = "[" + rows.join(",") + "]";

let total = 0;
for (let i = 0; i < 1000; i++) {
  const records = JSON.parse(text);
  for (let j = 0; j < records.length; j++) {
    const record = records[j];
    total += record.id + record.name.length + record.tags.length + (record.counts.likes ?? 0);
  }
  const encoded = JSON.stringify(records);
  total += encoded.length;
}
console.log(total);
