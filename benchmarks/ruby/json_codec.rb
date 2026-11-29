require "json"

record_text = '{"id":42,"name":"Ada\\nLovelace","is_active":true,"email":null,"tags":["compiler","runtime"],"counts":{"views":7,"likes":3},"profile":{"city":"Porto","score":1.5}}'
text = "[" + Array.new(256, record_text).join(",") + "]"

total = 0
1000.times do
  records = JSON.parse(text)
  records.each do |record|
    total += record["id"] + record["name"].bytesize + record["tags"].length + (record["counts"]["likes"] || 0)
  end
  encoded = JSON.generate(records)
  total += encoded.bytesize
end
puts total
