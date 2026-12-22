#!/bin/zsh
# 2.1.0에서 쓰던 저장 이름이 지금 코드에도 모두 있는지 본다(업데이트 때 설정을 잃지 않게).
# 새 디자인에서 일부러 없애거나 읽지 않게 된 이름은 gone에 까닭과 함께 적는다.
cd "$(dirname "$0")/.." || exit 2
base=v2.1.0
gone=()
names() { grep -oE '(forKey: (key\()?|[kK]ey(: String)? *(=|\{) *|load\(|save\([a-zA-Z]+, )"[^"]+"|"(used|taskOrder|kbOriginal|pet)\.[^"]*"' | grep -oE '"[^"]+"' | sort -u }
missing=0
for k in $(git grep -h "" $base -- Sources/Tasky | names); do
  [[ " ${gone[*]} " == *" $k "* ]] && continue
  grep -rqF -- "$k" Sources/Tasky || { echo "없어진 저장 이름: $k"; missing=1 }
done
echo "2.1.0 저장 이름 $(git grep -h "" $base -- Sources/Tasky | names | wc -l | tr -d ' ')개 확인"
exit $missing