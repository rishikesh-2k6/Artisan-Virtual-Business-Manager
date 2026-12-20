"""Artisan sign-up / login / token identity / admin profiles, against mocked AWS (moto).

Run from the repo root:
  uv run --python 3.12 --with boto3 --with "moto[s3,dynamodb,cognitoidp]" --with sarvamai python -I backend/tests/test_artisan_auth.py
"""
import sys, os, json
api = sys.argv[1] if len(sys.argv) > 1 else str(__import__("pathlib").Path(__file__).resolve().parents[1] / "api")
sys.path.insert(0, api)
os.environ.update(AWS_DEFAULT_REGION="ap-south-1", AWS_REGION="ap-south-1", AWS_ACCESS_KEY_ID="x", AWS_SECRET_ACCESS_KEY="x",
                  TABLE_NAME="t", MEDIA_BUCKET="media-test-bucket", ARTISAN_AUTH="cognito", REQUIRE_ADMIN_VERIFICATION="true")
from moto import mock_aws
import boto3
with mock_aws():
    ddb = boto3.resource("dynamodb", region_name="ap-south-1")
    ddb.create_table(TableName="t", KeySchema=[{"AttributeName": "PK", "KeyType": "HASH"}, {"AttributeName": "SK", "KeyType": "RANGE"}],
                     AttributeDefinitions=[{"AttributeName": "PK", "AttributeType": "S"}, {"AttributeName": "SK", "AttributeType": "S"}],
                     BillingMode="PAY_PER_REQUEST")
    boto3.client("s3", region_name="ap-south-1").create_bucket(Bucket="media-test-bucket", CreateBucketConfiguration={"LocationConstraint": "ap-south-1"})
    cog = boto3.client("cognito-idp", region_name="ap-south-1")
    pool = cog.create_user_pool(PoolName="a", Policies={"PasswordPolicy": {"MinimumLength": 8, "RequireNumbers": True,
        "RequireUppercase": False, "RequireLowercase": False, "RequireSymbols": False}})["UserPool"]["Id"]
    client = cog.create_user_pool_client(UserPoolId=pool, ClientName="c", ExplicitAuthFlows=["ALLOW_USER_PASSWORD_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"])["UserPoolClient"]["ClientId"]
    os.environ.update(ARTISAN_USER_POOL_ID=pool, ARTISAN_USER_POOL_CLIENT_ID=client)
    import handler
    def call(method, path, body=None, claims=None, qs=None):
        ev = {"rawPath": path, "requestContext": {"http": {"method": method}}, "headers": {"x-artisan-phone": "+919999999999"}}
        if body is not None: ev["body"] = json.dumps(body)
        if claims: ev["requestContext"]["authorizer"] = {"jwt": {"claims": claims}}
        if qs: ev["queryStringParameters"] = qs
        r = handler.lambda_handler(ev, None); return r["statusCode"], json.loads(r["body"])
    good = {"phone": "98765 43210", "password": "clay2026pot", "name": "Isha Devi", "craft": "occ_potter", "aadhaarLast4": "9630", "language": "or", "district": "Khurda"}
    assert call("POST", "/auth/signup", {**good, "phone": "12345"})[0] == 400
    assert call("POST", "/auth/signup", {**good, "password": "short1"})[1]["code"] == "weak_password"
    assert call("POST", "/auth/signup", {**good, "password": "onlyletters"})[1]["code"] == "weak_password"
    assert call("POST", "/auth/signup", {**good, "aadhaarLast4": ""})[1]["code"] == "invalid_aadhaar"
    st, r = call("POST", "/auth/signup", {**good, "name": "<b>Isha</b> Devi"})
    assert st == 201 and r["idToken"] and r["refreshToken"] and r["profile"]["phone"] == "+919876543210", (st, r)
    assert r["profile"]["name"] == "bIsha/b Devi" or "<" not in r["profile"]["name"]
    assert "aadhaar" not in json.dumps(r).lower().replace("aadhaarlast4", "") 
    st, r = call("POST", "/auth/signup", good); assert st == 409 and r["code"] == "account_exists", (st, r)
    st, r = call("POST", "/auth/login", {"phone": "+919876543210", "password": "wrongpass1"}); assert st == 401 and r["code"] == "login_failed"
    st, r = call("POST", "/auth/login", {"phone": "9876543210", "password": "clay2026pot"}); assert st == 200 and r["profile"]["craft"] == "occ_potter"
    st, r2 = call("POST", "/auth/refresh", {"refreshToken": r["refreshToken"]}); assert st == 200 and r2["idToken"], (st, r2)
    print("signup/login/refresh OK")
    # identity comes only from the token
    st, r = call("GET", "/listings"); assert st == 401, (st, r)
    st, r = call("GET", "/profile"); assert st == 401
    claims = {"cognito:username": "+919876543210"}
    st, r = call("GET", "/profile", claims=claims); assert st == 200 and r["profile"]["district"] == "Khurda"
    st, r = call("POST", "/profile", {"name": "Isha D", "craft": "bad"}, claims=claims); assert st == 400
    st, r = call("POST", "/profile", {"name": "Isha D", "district": "Puri"}, claims=claims); assert r["profile"]["name"] == "Isha D" and r["profile"]["district"] == "Puri"
    st, r = call("GET", "/listings", claims=claims); assert st == 200 and r["count"] == 0
    st, r = call("GET", "/orders", claims=claims); assert st == 200
    print("token identity OK")
    # a product for this artisan
    ddb.Table("t").put_item(Item={"PK": "ARTISAN#+919876543210", "SK": "PRODUCT#p1", "status": "APPROVED", "verificationStatus": "PENDING", "titleEn": "Pot", "createdAt": "2026-12-20"})
    st, r = call("GET", "/listings", claims=claims); assert r["count"] == 1  # PROFILE row not returned as product
    admin = {"cognito:groups": "[admins]", "email": "ops@example.com"}
    st, r = call("GET", "/admin/artisans", claims=admin); a = r["items"][0]
    assert a["name"] == "Isha D" and a["hasAccount"] and a["products"] == 1 and a["pending"] == 1 and a["aadhaarLast4"] == "9630", a
    st, r = call("GET", "/admin/artisan", claims=admin, qs={"phone": "+919876543210"})
    assert st == 200 and r["profile"]["name"] == "Isha D" and len(r["products"]) == 1 and r["products"][0]["verificationStatus"] == "PENDING"
    st, r = call("GET", "/admin/artisan", claims=admin, qs={"phone": "+910000000000"}); assert st == 404, (st, r)
    st, r = call("GET", "/admin/stats", claims=admin); assert r["products"] == 1, r
    st, r = call("GET", "/admin/listings", claims=admin, qs={"verification": "ALL"}); assert r["count"] == 1
    # block / unblock
    st, r = call("POST", "/admin/artisans/status", {"artisanPhone": "+919876543210", "enabled": False}, claims=admin); assert st == 200 and r["profile"]["accountStatus"] == "BLOCKED", (st, r)
    st, r = call("POST", "/auth/login", {"phone": "9876543210", "password": "clay2026pot"}); assert st == 403 and r["code"] == "account_blocked", (st, r)
    st, r = call("GET", "/listings", claims=claims); assert st == 401 and r["code"] == "account_blocked", (st, r)
    st, r = call("POST", "/admin/artisans/status", {"artisanPhone": "+919876543210", "enabled": True}, claims=admin); assert r["profile"]["accountStatus"] == "ACTIVE"
    st, r = call("POST", "/auth/login", {"phone": "9876543210", "password": "clay2026pot"}); assert st == 200
    st, r = call("POST", "/admin/artisans/status", {"artisanPhone": "+919876543210", "enabled": "no"}, claims=admin); assert st == 400
    st, r = call("POST", "/admin/artisans/status", {"artisanPhone": "+919876543210", "enabled": False}, claims=claims); assert st == 403
    print("admin profiles + block OK")
    # public storefront shows only buyer-facing fields
    t = ddb.Table("t")
    t.update_item(Key={"PK": "ARTISAN#+919876543210", "SK": "PRODUCT#p1"},
                  UpdateExpression="SET verificationStatus = :v, verifiedBy = :a, rawMaterialCost = :c, studioImageKey = :k",
                  ExpressionAttributeValues={":v": "VERIFIED", ":a": "ops@example.com", ":c": 120, ":k": "studio/p1.jpg"})
    st, r = call("GET", "/storefront"); item = r["items"][0]
    blob = json.dumps(r)
    assert "+919876543210" not in blob and "ops@example.com" not in blob and "rawMaterialCost" not in blob and "PK" not in item, item
    assert item["titleEn"] == "Pot" and item["studioImageUrl"].startswith("https://"), item
    print("storefront allow-list OK")
    # approve: own existing product only, price checked
    st, r = call("POST", "/listings/nope/approve", {"finalPrice": 100}, claims=claims); assert st == 404, (st, r)
    st, r = call("POST", "/listings/p1/approve", {"finalPrice": -5}, claims=claims); assert st == 400, (st, r)
    st, r = call("POST", "/listings/p1/approve", {"finalPrice": "NaN"}, claims=claims); assert st == 400, (st, r)
    st, r = call("POST", "/listings/p1/approve", {"finalPrice": 1500}, claims=claims); assert st == 200 and r["verificationStatus"] == "PENDING", (st, r)
    st, r = call("POST", "/presign", {"fileType": "image", "extension": "../x"}, claims=claims); assert st == 400, (st, r)
    print("approve + presign validation OK")
    # daily limit on paid calls
    handler.DAILY_LIMITS["/speak"] = 2
    codes = [call("POST", "/speak", {"text": "", "language": "or"}, claims=claims)[0] for _ in range(3)]
    assert codes[-1] == 429 and 429 not in codes[:2], codes
    print("daily limit OK", codes)
    # account deletion: login, profile, products, usage gone; orders kept
    t.put_item(Item={"PK": "ARTISAN#+919876543210", "SK": "ORDER#o1", "status": "RECEIVED"})
    st, r = call("POST", "/account/delete", {}, claims=claims); assert st == 200 and r["deleted"], (st, r)
    left = [x["SK"] for x in t.query(KeyConditionExpression=__import__("boto3").dynamodb.conditions.Key("PK").eq("ARTISAN#+919876543210"))["Items"]]
    assert left == ["ORDER#o1"], left
    st, r = call("POST", "/auth/login", {"phone": "9876543210", "password": "clay2026pot"}); assert st == 401, (st, r)
    print("account deletion OK")
    st, r = call("GET", "/health"); assert r["auth"] == "cognito"
    st, r = call("GET", "/storefront"); assert st == 200 and r["count"] == 0
    print("ALL PASSED")
