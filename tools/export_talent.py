import io
from openpyxl import load_workbook
wb = load_workbook(r'C:\Users\zy\Desktop\demo天赋.xlsx', data_only=True)
ws = wb['Sheet1']
rows_out = []
seen = {}
def q(x):
    x = str(x).replace('\n', '；').replace('\r', '')
    x = x.replace('"', '""')
    return '"' + x + '"' if (',' in x or '；' in x or '"' in x) else x
for i, row in enumerate(ws.iter_rows(min_row=2, values_only=True), start=2):
    name = ('' if row[1] is None else str(row[1])).strip()
    if name == '':
        continue
    cid = 'card%d' % i
    base = cid; n = 1
    while cid in seen:
        cid = '%s_%d' % (base, n); n += 1
    seen[cid] = True
    vals = [cid, name,
            ('' if row[2] is None else str(row[2])).upper(),
            ('' if row[3] is None else str(row[3])),
            ('' if row[4] is None else str(row[4])),
            ('' if row[5] is None else str(row[5])),
            ('' if row[6] is None else str(row[6])),
            ('' if row[7] is None else str(row[7])),
            ('' if row[8] is None else str(row[8])),
            ('' if row[9] is None else str(row[9]))]
    rows_out.append(','.join(q(v) for v in vals))
hdr = 'id,名称,稀有度,卡片词条,效果,描述,解锁条件,占格,进化目标,图标'
with io.open(r'D:\AI\aaa02\守护菲比\tools\talent_export.csv', 'w', encoding='utf-8-sig') as f:
    f.write(hdr + '\n' + '\n'.join(rows_out))
print('cards =', len(rows_out))
