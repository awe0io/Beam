FROM python:3.13-slim
COPY requirements.txt /app/
RUN pip install --no-cache-dir --require-hashes -r /app/requirements.txt
COPY mailcode.py homeserver.py login.py apple.py usernames.py /app/
# 固定的普通用户：密码文件给它读（server/deploy/README.md“邮箱验证码”）。
USER 10001:10001
ENV PYTHONUNBUFFERED=1
CMD ["python", "/app/mailcode.py"]
