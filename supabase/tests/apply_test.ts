import { assertEquals } from "@std/assert";
import { apply, type Command, itemSchema, type MirrorItem } from "../functions/daygrid/model.ts";
import cases from "./fixtures/apply_cases.json" with { type: "json" };

// 앱 테스트(RemoteCommandTests)도 같은 파일을 읽는다. 서버의 apply와 앱의 Item이 같은 결과를 내는지 본다.
// "나중에" 맨 위 순서는 모든 사례에서 -1이다.
for (const { name, item, command, expected } of cases) {
  Deno.test(`변경 → 사본: ${name}`, () => {
    const before = item === null ? null : itemSchema.parse(item);
    assertEquals(apply(command as Command, before, -1), expected as MirrorItem | null);
  });
}
