# 좌석 앱 독립 QA

[기능 지도와 조합별 결과](QA.html)를 브라우저에서 연다. 기능을 누르면 이전 동작과 다음 동작, 이동 조건이 나온다. **수정 전후 비교**에서 실패했던 입력을 고르면 기대 결과와 실제 결과를 대조할 수 있다. 호출 순서가 있는 시험은 상세 기록도 펼칠 수 있다.

개별 조사 문서에서 언급한 원시 실행 로그와 중간 결과는 로컬에 보관한다. 저장소에는 보고서 재생성에 필요한 비교 데이터와 최종 결과를 포함한다.

## 범위

이전 대화를 전달받지 않은 에이전트 3명이 [화면과 기능 지도](independent/report.md), [자동 동작 조합](matrix/README.md), [장애 주입](faults/report.md)을 각각 조사했다. 추가로 만료부터 재배정까지의 흐름과 교체 복구를 별도 모형으로 검사했다.

| 검사 | 생성 | 실행 | 최종 실패 |
|---|---:|---:|---:|
| 예약 시작·교체·연장·종료·동시 동작·복구·지연 배정 | 2,792 | 2,760 | 0 |
| 만료부터 종료까지 | 384 | 384 | 0 |
| 교체 복구 분기 | 114 | 114 | 0 |

이미 이용 중인 배정에 미확정 → 이용 시작 전이를 다시 적용하는 32개는 성립하지 않는다. 수정 전 실패가 연결된 232행에는 같은 원인이 반복된다. 화면 시험과 장애 재현은 위 숫자에 더하지 않았다.

- [만료 시험](../test/lifecycle_matrix_test.dart)은 관내 연장 성공·거절, 외출 해제, 미확정 만료에 연장 설정, 선점, 세션 만료, 응답 유실, 재배정 확정, 종료 방식을 조합한다. 유지가 연장 작업을 깨워도 거절 직후 같은 요청을 반복하지 않는지 검사한다.
- [교체 시험](../test/swap_matrix_test.dart)은 동의와 중지 시점, 반납·예약·복구 단계별 응답을 바꾼다. 이전 단계에서 끝나면 이후 응답을 더 곱하지 않는다. 반납을 이미 시작한 뒤 중지하면 진행 중인 교체 또는 복구를 마친다.
- [화면 시험](../test/blind_product_test.dart)과 [조회 복구 시험](../test/seat_page_recovery_test.dart)은 입력 변경, 수동 반납, 조회 실패 등 사용자 행동을 재현한다.
- 독립 조사에서 41개 기능·상태와 104개 전이를 추적했다. [현재 지도](graph.json)는 홈 바로가기와 두 번 누르기를 포함해 42개 상태와 113개 전이를 표시한다. 시험군 링크는 관련 동작을 찾기 위한 것이다. 각 화살표를 실제 실행했다는 표시는 아니다. 모든 조합은 각 시험군에 정의한 값과 순서에 한정된다.
- 학교 서버의 실제 배정, 다른 이용자와의 경쟁, 기기 절전·알림, 업데이트 설치는 검증하지 않았다. 재예약은 해제를 감지한 뒤 시도한다. 같은 좌석 확보는 보장되지 않는다.

## 화면 회귀 검사

[두 번 누르기 시험](../test/double_action_test.dart)은 홈 미리보기·확대 도면·번호 목록에서 단건 예약과 순위 대기를 검사한다. 위 조합 수에는 포함하지 않는다.

[휴대폰 홈](screens/ux-map-phone.png) · [넓은 창](screens/ux-map-desktop.png) · [확대 도면](screens/ux-map.png)

[홈](../test/home_ux_test.dart), [좌석 유지](../test/keep_page_interaction_test.dart), [내 좌석](../test/my_seat_page_test.dart), [도면](../test/seat_map_test.dart)을 별도로 검사한다. 홈 화면 캡처는 아래 명령으로 재생성한다. 원본 도면에 가상 좌석 상태를 적용한다.

```powershell
flutter test --no-pub --dart-define=UX_CAPTURE=true test/home_ux_test.dart
```

## 재실행

앱 폴더에서 실행한다. 설치 관련 파일을 정리하는 Windows 설치 시험은 제외한다. 가상 서버와 가상 시계를 사용한다.

```powershell
$suite = Get-ChildItem test/*_test.dart | Where-Object Name -ne 'windows_installer_test.dart' | ForEach-Object FullName
flutter test --no-pub -r expanded --dart-define=MATRIX_REPORT=true --dart-define=SWAP_REPORT=qa/swap/final.json --dart-define=LIFE_REPORT=qa/life/final.json @suite
flutter analyze --no-pub
python qa/report.py
```

보고서는 번호가 가장 큰 matrix/run 파일과 life·swap의 final 파일을 읽는다. 비교용 원본은 그대로 둔다. 시험 도중 생긴 가상 시계·응답 설정 오류는 제품 결함 비교에서 제외했다.
