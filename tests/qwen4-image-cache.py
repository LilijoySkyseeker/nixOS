"""GPU regression for an isolated declared router; unloads its models between cases."""
import argparse
import base64
import json
from pathlib import Path
import time
import urllib.error
import urllib.request

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--url', required=True)
parser.add_argument('--report', type=Path, required=True)
parser.add_argument('--context', type=int, default=262144)
parser.add_argument('--model', default='qwen4-35b-a3b')
args = parser.parse_args()
if args.report.exists():
    parser.error('refusing to overwrite a retained receipt')
image = base64.b64encode((Path(__file__).parent / 'fixtures/local-ai-vision.png').read_bytes()).decode()
report = {'started': time.time(), 'model': args.model, 'cases': {}, 'passed': False}


def request(path, data=None, method=None):
    raw = None if data is None else json.dumps(data).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(args.url + path, data=raw, method=method,
                                    headers={'content-type': 'application/json'}), timeout=180) as response:
            return {'status': response.status, 'body': json.loads(response.read() or b'{}')}
    except urllib.error.HTTPError as error:
        return {'status': error.code, 'body': error.read().decode()}


def chat(messages, maximum=32, vision=False):
    return request('/v1/chat/completions', {
        'model': args.model, 'messages': messages, 'max_tokens': maximum,
        'chat_template_kwargs': {'enable_thinking': False},
        'temperature': 0.7 if vision else 0, 'top_p': 0.8 if vision else 1,
        'top_k': 20 if vision else 1, 'presence_penalty': 1.5,
    })


def user(text):
    return [{'role': 'user', 'content': text}]


def image_messages():
    return user([{'type': 'text', 'text': 'Read the three lines in this image exactly.'},
                 {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,' + image}}])


def message(response):
    assert response['status'] == 200, response
    return response['body']['choices'][0]['message']


def cached(response):
    return response['body']['usage']['prompt_tokens_details']['cached_tokens']


def save():
    args.report.write_text(json.dumps(report, indent=2) + '\n')


try:
    for name in ['fresh', 'text', 'image', 'image_400', 'image_append']:
        assert request('/api/models/unload', method='POST')['status'] == 200
        row = report['cases'][name] = {}
        if name == 'text':
            row['predecessor'] = chat(user('What is 2+2? Answer only the number.'))
            assert message(row['predecessor'])['content'].strip() == '4'
        if name.startswith('image'):
            row['image'] = chat(image_messages(), 256, vision=True)
            save()
            assert all(word in message(row['image'])['content'] for word in ['7392', 'BLUE', 'HIPFIRE TEST'])
        if name == 'image_400':
            row['overcontext'] = chat(user(' x' * (args.context + 8192)), 16)
            save()
            assert row['overcontext']['status'] == 400, row['overcontext']
        messages = user('Answer exactly READY.')
        if name == 'image_append':
            messages = image_messages() + [message(row['image'])] + messages
        row['ready'] = chat(messages)
        save()
        assert message(row['ready'])['content'].strip() == 'READY', row['ready']
        if name in ['image', 'image_400']:
            assert cached(row['ready']) == 0, 'multimodal rewind must reprocess'
        if name == 'text':
            assert cached(row['ready']) > 0, 'safe text reuse must remain enabled'
        if name == 'image_append':
            previous = row['image']['body']
            assert previous['choices'][0]['finish_reason'] == 'stop'
            boundary = previous['usage']['prompt_tokens'] + previous['usage']['completion_tokens'] - 1
            assert cached(row['ready']) >= boundary, 'complete image history must remain cached'
    report['passed'] = True
finally:
    report['unload'] = request('/api/models/unload', method='POST')
    report['finished'] = time.time()
    save()
print('Image rewind/recovery and safe text/image continuation passed')
