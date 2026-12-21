"""Disposable S3 lab for the app and S3Tests.

In a virtual environment, run pip install 'moto[server]' and python TestLab/s3.py.
Use lab-s3-buckets to create buckets. Open Test lab → Direct → lab-s3 in the sample tree, or launch it directly:
open -n build/Build/Products/Release/Termstead.app --args -sb-sample YES -sb-connect lab-s3
Set TEST_RUNNER_TERMSTEAD_S3_LAB=1 on xcodebuild test to include the live tests.
"""
from threading import Event

import boto3
from moto.server import ThreadedMotoServer


def seed_versions(s3):
    bucket = "termstead-versions"
    if any(item["Name"] == bucket for item in s3.list_buckets()["Buckets"]):
        return
    s3.create_bucket(Bucket=bucket)
    s3.put_bucket_versioning(Bucket=bucket, VersioningConfiguration={"Status": "Enabled"})
    for key in ["config.json", "archive/settings.json"]:
        for revision in ["development", "staging", "production"]:
            s3.put_object(Bucket=bucket, Key=key, ContentType="application/json",
                          Body=('{"environment": "%s"}' % revision).encode())
    s3.delete_object(Bucket=bucket, Key="archive/settings.json")


def main():
    server = ThreadedMotoServer(ip_address="127.0.0.1", port=19091)
    server.start()
    try:
        s3 = boto3.client("s3", endpoint_url="http://127.0.0.1:19091",
                          region_name="us-east-1", aws_access_key_id="example",
                          aws_secret_access_key="example-secret")
        s3.create_bucket(Bucket="termstead-lab")
        for key in ["logs/access.log", "logs/Архив 100% + test.txt", "releases/latest.json", "README.md"]:
            s3.put_object(Bucket="termstead-lab", Key=key, Body=b"termstead\n")
        s3.put_object(Bucket="termstead-lab", Key="demo-properties.json",
                      Body=b'{"environment":"demo"}', ContentType="application/json",
                      ServerSideEncryption="AES256", StorageClass="STANDARD_IA",
                      Metadata={"project": "Termstead", "environment": "demo", "build": "42"})
        seed_versions(s3)
        print("S3 lab on http://127.0.0.1:19091 (example / example-secret). Ctrl-C stops the server.")
        Event().wait()
    except KeyboardInterrupt:
        pass
    finally:
        server.stop()


if __name__ == "__main__":
    main()
