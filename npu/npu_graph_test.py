#!/usr/bin/env python3
# Cover the CPU fallback ops in npu_graph without invoking the NPU.
import os, tempfile
import numpy as np, onnx
from onnx import helper, TensorProto, numpy_helper
import npu_graph

F = TensorProto.FLOAT

# build and save a one-input ONNX graph
def save(nodes, inits, out_name, out_shape):
    graph = helper.make_graph(nodes, 't',
        [helper.make_tensor_value_info('input', F, [1])],
        [helper.make_tensor_value_info(out_name, F, out_shape)], inits)
    model = helper.make_model(graph, opset_imports=[helper.make_operatorsetid('', 12)])
    model.ir_version = 7
    onnx.checker.check_model(model)
    fd, path = tempfile.mkstemp(suffix='.onnx'); os.close(fd)
    onnx.save(model, path); return path

# elementwise, average pool, flatten, gemm, softmax
def test_mlp():
    x = np.random.RandomState(1).uniform(-1, 1, (1, 8, 4, 4)).astype(np.float32)
    W = np.random.RandomState(2).uniform(-.2, .2, (32, 5)).astype(np.float32)
    b = np.random.RandomState(3).uniform(-.1, .1, (5,)).astype(np.float32)
    nodes = [
        helper.make_node('Mul', ['input', 'two'], ['m']),
        helper.make_node('Add', ['m', 'one'], ['a']),
        helper.make_node('Sigmoid', ['a'], ['s']),
        helper.make_node('AveragePool', ['s'], ['p'], kernel_shape=[2, 2], strides=[2, 2]),
        helper.make_node('Flatten', ['p'], ['f'], axis=1),
        helper.make_node('Gemm', ['f', 'W', 'b'], ['g']),
        helper.make_node('Softmax', ['g'], ['out'], axis=1),
    ]
    inits = [numpy_helper.from_array(np.array(2.0, np.float32), 'two'),
             numpy_helper.from_array(np.array(1.0, np.float32), 'one'),
             numpy_helper.from_array(W, 'W'), numpy_helper.from_array(b, 'b')]
    path = save(nodes, inits, 'out', [1, 5])
    y, _, _ = npu_graph.run(path, {'input': x})
    p = (x * 2 + 1)
    p = 1 / (1 + np.exp(-p))
    p = p.reshape(1, 8, 2, 2, 2, 2).mean(axis=(3, 5))
    p = p.reshape(1, 32) @ W + b
    e = np.exp(p - p.max(1, keepdims=True)); ref = e / e.sum(1, keepdims=True)
    assert np.allclose(y, ref, atol=1e-5), (y, ref)
    os.unlink(path); print('mlp PASS')

# reshape, concat, transpose, div, tanh, reduce mean
def test_shape():
    x = np.random.RandomState(4).uniform(0.1, 2, (1, 1, 4, 4)).astype(np.float32)
    nodes = [
        helper.make_node('Reshape', ['input', 'shape'], ['r']),
        helper.make_node('Concat', ['r', 'r'], ['c'], axis=1),
        helper.make_node('Transpose', ['c'], ['t'], perm=[1, 0]),
        helper.make_node('Div', ['t', 'two'], ['d']),
        helper.make_node('Tanh', ['d'], ['h']),
        helper.make_node('ReduceMean', ['h'], ['m'], axes=[1], keepdims=1),
        helper.make_node('Identity', ['m'], ['out']),
    ]
    inits = [numpy_helper.from_array(np.array([1, 16], np.int64), 'shape'),
             numpy_helper.from_array(np.array(2.0, np.float32), 'two')]
    path = save(nodes, inits, 'out', [32, 1])
    y, _, _ = npu_graph.run(path, {'input': x})
    r = x.reshape(1, 16); c = np.concatenate([r, r], axis=1)
    d = np.transpose(c, (1, 0)) / 2; h = np.tanh(d)
    ref = h.mean(axis=1, keepdims=True)
    assert np.allclose(y, ref, atol=1e-6), (y, ref)
    os.unlink(path); print('shape PASS')

# batch norm, max pool fallback, global average pool
def test_norm():
    x = np.random.RandomState(5).uniform(-1, 1, (1, 4, 8, 8)).astype(np.float32)
    s = np.array([1.1, 0.9, 1.0, 1.2], np.float32)
    b = np.array([0.1, -0.1, 0.0, 0.2], np.float32)
    mu = np.array([0.0, 0.1, -0.1, 0.05], np.float32)
    var = np.array([1.0, 0.8, 1.2, 0.9], np.float32)
    nodes = [
        helper.make_node('BatchNormalization', ['input', 's', 'b', 'mu', 'var'], ['n']),
        helper.make_node('MaxPool', ['n'], ['p'], kernel_shape=[2, 2], strides=[2, 2]),
        helper.make_node('GlobalAveragePool', ['p'], ['g']),
        helper.make_node('Flatten', ['g'], ['out']),
    ]
    inits = [numpy_helper.from_array(a, n) for a, n in [(s, 's'), (b, 'b'), (mu, 'mu'), (var, 'var')]]
    path = save(nodes, inits, 'out', [1, 4])
    y, _, _ = npu_graph.run(path, {'input': x})
    n = (x - mu.reshape(1, 4, 1, 1)) / np.sqrt(var.reshape(1, 4, 1, 1) + 1e-5)
    n = n * s.reshape(1, 4, 1, 1) + b.reshape(1, 4, 1, 1)
    p = n.reshape(1, 4, 4, 2, 4, 2).max(axis=(3, 5))
    ref = p.mean(axis=(2, 3)).reshape(1, 4)
    assert np.allclose(y, ref, atol=1e-5), (y, ref)
    os.unlink(path); print('norm PASS')

if __name__ == '__main__':
    test_mlp(); test_shape(); test_norm(); print('PASS')
