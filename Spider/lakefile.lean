import Lake
open Lake DSL

package spider

require oria from "../../oria"

input_file robot where
  path := "assets/robot.json"

input_file collision where
  path := "assets/collision.json"

input_file policy where
  path := "assets/policy.json"

@[default_target]
lean_lib Spider where
  needs := #[robot, collision, policy]

lean_lib SpiderTests
