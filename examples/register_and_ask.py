"""Make a table you loaded into Kinetica part of a Toolbelt namespace, then ask about it.

Registering moves no data: Toolbelt records that the table belongs to the namespace, reads its
schema, and from then on its agent and SQL tools can use it. Run once per table.

    python register_and_ask.py tracks.positions "How many aircraft are airborne right now?"
"""
import asyncio
import json
import sys

from tb import Toolbelt


async def main(table, question):
    async with Toolbelt("setup") as tb:
        desc = "Live aircraft positions (ADS-B), one row per report"
        try:  # Toolbelt 0.3 names the argument `table`
            reg = await tb.call("toolbelt_register_table", table=table, description=desc)
        except RuntimeError as err:  # 0.2 called it `kinetica_table`
            if "table" not in str(err):
                raise
            reg = await tb.call("toolbelt_register_table", kinetica_table=table, description=desc)
        print("registered:", json.dumps(reg)[:300])
        ans = await tb.call("toolbelt_ask", question=question)
        print(json.dumps(ans, indent=2)[:3000])


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1], sys.argv[2]))
