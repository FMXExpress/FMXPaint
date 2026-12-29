AI test fixtures (tests/TestAi.dpr).

model_<owner>__<name>.json
  Model objects in the shape of GET https://api.replicate.com/v1/models/{owner}/{name}
  (owner, name, description, latest_version.id / openapi_schema). The schemas are
  the real ones Replicate published for these models on 2026-12-29, taken from the
  public model pages (which embed the same openapi_schema, dereferenced); "paths"
  and the prediction wrapper schemas are left out.
model_clarity_refform.json
  The clarity-pro-upscaler schema rewritten into the API's non-dereferenced form
  (enum inputs as allOf + $ref), to test $ref resolution.
error_402.json
  A real error body from api.replicate.com (account without billing).
Prediction responses (created/processing/succeeded/failed/canceled) are built in
TestAi.dpr following the documented prediction object.
No tokens or credentials appear in any fixture.
